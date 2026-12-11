param(
    [string]$InstanceId = 'i-061b1d7ff028ab8a7',
    [string]$Region = 'eu-central-1',
    [string]$Profile = 'terraform',
    [string]$CommandId,
    [ValidateRange(1, 180)]
    [int]$WaitTimeoutMinutes = 50,
    [ValidateRange(5, 300)]
    [int]$PollIntervalSeconds = 15
)

$ErrorActionPreference = 'Stop'

function Invoke-AwsCli {
    param([Parameter(Mandatory)][string[]]$Arguments)

    $output = & aws @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    $text = ($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
    if ($exitCode -ne 0) {
        throw "AWS CLI failed (exit $exitCode): $text"
    }
    return $text
}

if (-not (Get-Command aws -ErrorAction SilentlyContinue)) {
    throw 'AWS CLI was not found in PATH.'
}
if ($InstanceId -notmatch '^i-[0-9a-fA-F]{8}([0-9a-fA-F]{9})?$') {
    throw "Invalid EC2 InstanceId: $InstanceId"
}

if ([string]::IsNullOrWhiteSpace($CommandId)) {
    # No CommandId means explicitly send a new repair. Supplying -CommandId
    # switches to poll-only mode and never calls ssm send-command.
    $scriptPath = Join-Path $PSScriptRoot 'nat-repair-ssm.sh'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw "Repair script not found: $scriptPath"
    }

    $repairScript = [System.IO.File]::ReadAllText($scriptPath)
    $scriptBytes = [System.Text.Encoding]::UTF8.GetBytes($repairScript)
    $compressedStream = [System.IO.MemoryStream]::new()
    try {
        $gzipStream = [System.IO.Compression.GZipStream]::new(
            $compressedStream,
            [System.IO.Compression.CompressionLevel]::Optimal,
            $true
        )
        try {
            $gzipStream.Write($scriptBytes, 0, $scriptBytes.Length)
        }
        finally {
            $gzipStream.Dispose()
        }
        $payload = [Convert]::ToBase64String($compressedStream.ToArray())
    }
    finally {
        $compressedStream.Dispose()
    }

    # The payload contains the local script as gzip+base64. JSON is serialized
    # structurally and sent through a temporary file to avoid shell quoting.
    $remoteCommand = "printf '%s' '$payload' | base64 --decode | gzip --decompress > /tmp/nat-repair-ssm.sh && chmod 0700 /tmp/nat-repair-ssm.sh && /bin/bash /tmp/nat-repair-ssm.sh"
    $request = @{
        DocumentName    = 'AWS-RunShellScript'
        DocumentVersion = '$DEFAULT'
        InstanceIds     = @($InstanceId)
        Comment         = 'Repair NAT bootstrap without replacing the EC2 instance'
        TimeoutSeconds  = 1800
        Parameters      = @{
            commands         = @($remoteCommand)
            executionTimeout = @('900')
        }
    }

    $jsonPath = Join-Path ([System.IO.Path]::GetTempPath()) ("nat-ssm-{0}.json" -f [guid]::NewGuid().ToString('N'))
    try {
        $json = $request | ConvertTo-Json -Depth 8
        [System.IO.File]::WriteAllText($jsonPath, $json, [System.Text.UTF8Encoding]::new($false))
        $sendArgs = @(
            '--profile', $Profile, '--region', $Region,
            'ssm', 'send-command', '--cli-input-json', "file://$jsonPath", '--output', 'json'
        )
        $sendOutput = Invoke-AwsCli -Arguments $sendArgs
        $sendResponse = $sendOutput | ConvertFrom-Json
        $CommandId = [string]$sendResponse.Command.CommandId
        if ([string]::IsNullOrWhiteSpace($CommandId)) {
            throw "SSM send-command returned no CommandId. Response: $sendOutput"
        }
        Write-Host "SSM CommandId: $CommandId"
    }
    finally {
        if (Test-Path -LiteralPath $jsonPath) {
            Remove-Item -LiteralPath $jsonPath -Force
        }
    }
}
elseif ($CommandId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
    throw "Invalid SSM CommandId: $CommandId"
}
else {
    Write-Host "Poll-only mode: will inspect existing command $CommandId; no command will be sent."
}

$activeStatuses = @('Pending', 'Delayed', 'InProgress', 'Cancelling')
$terminalStatuses = @('Success', 'Failed', 'DeliveryTimedOut', 'ExecutionTimedOut', 'TimedOut', 'Undeliverable', 'Terminated', 'Cancelled', 'InvalidPlatform', 'AccessDenied')
$deadline = [DateTime]::UtcNow.AddMinutes($WaitTimeoutMinutes)
$invocation = $null
$lastPollError = $null
$lastShownStatus = $null
$pollNumber = 0

Write-Host "Polling SSM invocation for $InstanceId every $PollIntervalSeconds seconds (local limit: $WaitTimeoutMinutes minutes)."
do {
    $pollNumber++
    $getArgs = @(
        '--profile', $Profile, '--region', $Region,
        'ssm', 'get-command-invocation', '--command-id', $CommandId,
        '--instance-id', $InstanceId, '--output', 'json'
    )
    try {
        $getOutput = Invoke-AwsCli -Arguments $getArgs
        $invocation = $getOutput | ConvertFrom-Json
        $lastPollError = $null
        $status = [string]$invocation.Status
        $details = [string]$invocation.StatusDetails
        $signature = "$status|$details|$($invocation.ResponseCode)"
        if ($signature -ne $lastShownStatus -or ($pollNumber % 4) -eq 0) {
            Write-Host ("[{0:u}] Status={1}; Details={2}; ResponseCode={3}; Started={4}; Elapsed={5}" -f `
                [DateTime]::UtcNow, $status, $details, $invocation.ResponseCode, `
                $invocation.ExecutionStartDateTime, $invocation.ExecutionElapsedTime)
            $lastShownStatus = $signature
        }
        if ($status -notin $activeStatuses -and $status -notin $terminalStatuses) {
            Write-Warning "SSM returned an unrecognized status '$status' (details '$details'); continuing to poll."
        }
    }
    catch {
        $message = $_.Exception.Message
        # GetCommandInvocation is eventually consistent just after SendCommand.
        if ($message -match 'InvocationDoesNotExist|does not exist|not yet available') {
            $lastPollError = $message
            if (($pollNumber -eq 1) -or (($pollNumber % 4) -eq 0)) {
                Write-Host "[$([DateTime]::UtcNow.ToString('u'))] Invocation not visible yet; retrying read-only poll."
            }
        }
        else {
            throw "Could not poll SSM command $CommandId. $message"
        }
    }

    if ($invocation -and $invocation.Status -notin $activeStatuses) {
        break
    }
    if ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Seconds $PollIntervalSeconds
    }
} while ([DateTime]::UtcNow -lt $deadline)

if (-not $invocation -or $invocation.Status -in $activeStatuses) {
    $current = if ($invocation) { "$($invocation.Status) / $($invocation.StatusDetails)" } else { 'invocation not yet visible' }
    $errorSuffix = if ($lastPollError) { " Last read error: $lastPollError" } else { '' }
    throw "Local wait timed out. Command $CommandId is still $current. No retry was sent. Inspect this CommandId with list-command-invocations/get-command-invocation before deciding what to do.$errorSuffix"
}

Write-Host "Final status: $($invocation.Status) / $($invocation.StatusDetails) (ResponseCode=$($invocation.ResponseCode))"
if ($invocation.StandardOutputContent) {
    Write-Host '--- stdout ---'
    Write-Host $invocation.StandardOutputContent
}
if ($invocation.StandardErrorContent) {
    Write-Host '--- stderr ---'
    Write-Host $invocation.StandardErrorContent
}
if ($invocation.Status -ne 'Success') {
    throw "SSM command $CommandId ended with status $($invocation.Status) / $($invocation.StatusDetails). No retry was sent."
}
