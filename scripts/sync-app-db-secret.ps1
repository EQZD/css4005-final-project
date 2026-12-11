[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$terraformRoot = Join-Path $repoRoot 'deploy/aws/terraform'
$eksTerraformRoot = Join-Path $repoRoot 'deploy/aws/eks-app'
$region = 'eu-central-1'
$profile = 'terraform'

$sourceArn = & terraform "-chdir=$terraformRoot" output -raw database_secret_arn
if ($LASTEXITCODE -ne 0 -or -not $sourceArn) { throw 'Existing database secret ARN is unavailable.' }
$targetArn = & terraform "-chdir=$eksTerraformRoot" output -raw app_database_runtime_secret_arn
if ($LASTEXITCODE -ne 0 -or -not $targetArn) { throw 'Application-only database secret ARN is unavailable. Apply the EKS app Terraform stack first.' }
$migrationArn = & terraform "-chdir=$eksTerraformRoot" output -raw app_database_migration_secret_arn
if ($LASTEXITCODE -ne 0 -or -not $migrationArn) { throw 'Migration-only database secret ARN is unavailable. Apply the EKS app Terraform stack first.' }

# Capture the source secret in process memory; never write or echo it as output.
$raw = & aws secretsmanager get-secret-value --secret-id $sourceArn --region $region --profile $profile --query SecretString --output text
if ($LASTEXITCODE -ne 0 -or -not $raw) { throw 'Could not read the existing database secret; secret values are suppressed.' }
try {
    $source = ($raw -join "`n") | ConvertFrom-Json -ErrorAction Stop
} catch {
    throw 'The existing database secret is not valid JSON; its value is suppressed.'
}
$password = [string]$source.app_rw_password
if ($password.Length -lt 15) { throw 'The app_rw_password field is missing or shorter than 15 characters.' }
$adminPassword = [string]$source.admin_password
if ($adminPassword.Length -lt 15) { throw 'The admin_password field is missing or shorter than 15 characters.' }

$tempRoot = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'
$tempDir = Join-Path $tempRoot ("css4005-secret-sync-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempDir | Out-Null
try {
    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = Get-Acl -LiteralPath $tempDir
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRule($rule) }
    $access = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $currentSid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit',
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $acl.AddAccessRule($access)
    Set-Acl -LiteralPath $tempDir -AclObject $acl

    $appPayload = @{ app_rw_password = $password } | ConvertTo-Json -Compress
    $appFile = Join-Path $tempDir 'app-runtime-secret.json'
    [System.IO.File]::WriteAllText($appFile, $appPayload, [System.Text.UTF8Encoding]::new($false))
    & aws secretsmanager put-secret-value --secret-id $targetArn --secret-string ('file://' + $appFile) --region $region --profile $profile --query VersionId --output text | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not write the app-only runtime secret.' }

    $migrationPayload = @{ admin_password = $adminPassword; app_rw_password = $password } | ConvertTo-Json -Compress
    $migrationFile = Join-Path $tempDir 'migration-runtime-secret.json'
    [System.IO.File]::WriteAllText($migrationFile, $migrationPayload, [System.Text.UTF8Encoding]::new($false))
    & aws secretsmanager put-secret-value --secret-id $migrationArn --secret-string ('file://' + $migrationFile) --region $region --profile $profile --query VersionId --output text | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not write the migration-only database secret.' }
    Write-Host 'Updated app and migration database secrets. Secret values were not displayed.'
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    $raw = $null
    $source = $null
    $password = $null
    $adminPassword = $null
    $appPayload = $null
    $migrationPayload = $null
}
