[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[A-Za-z0-9._-]+$')]
    [string]$ImageTag
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$eksTerraformRoot = Join-Path $repoRoot 'deploy/aws/eks-app'
$dockerConfigDir = Join-Path ([System.IO.Path]::GetTempPath()) ('css4005-ecr-' + [guid]::NewGuid().ToString('N'))
$configPath = Join-Path $dockerConfigDir 'config.json'
$oldDockerConfig = $env:DOCKER_CONFIG

New-Item -ItemType Directory -Path $dockerConfigDir | Out-Null
try {
    $repository = & terraform "-chdir=$eksTerraformRoot" output -raw ecr_repository_url
    if ($LASTEXITCODE -ne 0 -or -not $repository) { throw 'ECR repository output is unavailable.' }
    $registry = $repository.Split('/')[0]
    $token = aws ecr get-login-password --profile terraform --region eu-central-1
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($token)) { throw 'Could not obtain an ECR authorization token.' }

    $auth = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('AWS:' + $token))
    $configJson = @{ auths = @{ $registry = @{ auth = $auth } } } | ConvertTo-Json -Depth 5 -Compress
    [System.IO.File]::WriteAllText($configPath, $configJson, [Text.Encoding]::ASCII)
    $token = $null
    $auth = $null
    $configJson = $null
    $env:DOCKER_CONFIG = $dockerConfigDir

    docker buildx build --platform linux/arm64 --tag ($repository + ':' + $ImageTag) --push $repoRoot
    if ($LASTEXITCODE -ne 0) { throw 'ARM64 image build or ECR push failed.' }
    Write-Host "Published $repository`:$ImageTag"
}
finally {
    if ($null -eq $oldDockerConfig) { Remove-Item Env:DOCKER_CONFIG -ErrorAction SilentlyContinue }
    else { $env:DOCKER_CONFIG = $oldDockerConfig }
    [System.IO.File]::Delete($configPath)
    [System.IO.File]::Delete((Join-Path $dockerConfigDir '.token_seed'))
    [System.IO.File]::Delete((Join-Path $dockerConfigDir '.token_seed.lock'))
}
