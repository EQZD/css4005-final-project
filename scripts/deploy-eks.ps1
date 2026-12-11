[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$AppOwner,

    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[A-Za-z0-9._-]+$')]
    [string]$ImageTag
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$terraformRoot = Join-Path $repoRoot 'deploy/aws/terraform'
$eksTerraformRoot = Join-Path $repoRoot 'deploy/aws/eks-app'
$kubeRoot = Join-Path $repoRoot 'deploy/kubernetes'
$context = 'ci-akim-eks'
$region = 'eu-central-1'
$profile = 'terraform'

function Invoke-AwsText {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    $result = & aws @Arguments
    if ($LASTEXITCODE -ne 0) { throw "AWS CLI failed (exit $LASTEXITCODE): aws $($Arguments -join ' ')" }
    return ($result -join "`n").Trim()
}

function Invoke-KubectlInput {
    param(
        [Parameter(Mandatory = $true)][string]$Arguments,
        [Parameter(Mandatory = $true)][string]$InputText
    )
    $kubectlPath = (Get-Command kubectl -ErrorAction Stop).Source
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $kubectlPath
    $start.Arguments = "--context $context $Arguments"
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $start
    if (-not $proc.Start()) { throw 'Could not start kubectl.' }
    $proc.StandardInput.Write($InputText)
    $proc.StandardInput.Close()
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    if ($stdout) { Write-Host $stdout.TrimEnd() }
    if ($proc.ExitCode -ne 0) { throw "kubectl failed (exit $($proc.ExitCode)): $($stderr.Trim())" }
}

foreach ($tool in @('aws', 'terraform', 'kubectl', 'docker')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "Required command not found: $tool" }
}

aws eks update-kubeconfig --name $context --region $region --profile $profile --alias $context | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not configure kubeconfig for the requested EKS context.' }
kubectl --context $context get nodes | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Cannot access EKS context '$context'." }

$appSecretArn = & terraform "-chdir=$terraformRoot" output -raw application_secret_arn
if ($LASTEXITCODE -ne 0 -or -not $appSecretArn) { throw 'Application secret ARN output is unavailable.' }
$appDbSecretArn = & terraform "-chdir=$eksTerraformRoot" output -raw app_database_runtime_secret_arn
if ($LASTEXITCODE -ne 0 -or -not $appDbSecretArn) { throw 'Application-only database secret ARN output is unavailable.' }
$migrationSecretArn = & terraform "-chdir=$eksTerraformRoot" output -raw app_database_migration_secret_arn
if ($LASTEXITCODE -ne 0 -or -not $migrationSecretArn) { throw 'Migration-only database secret ARN output is unavailable.' }
$dbHost = & terraform "-chdir=$terraformRoot" output -raw postgres_primary_private_ip
if ($LASTEXITCODE -ne 0 -or -not $dbHost) { throw 'M3 PostgreSQL primary output is unavailable.' }
$ecrRepository = & terraform "-chdir=$eksTerraformRoot" output -raw ecr_repository_url
if ($LASTEXITCODE -ne 0 -or -not $ecrRepository) { throw 'ECR repository output is unavailable.' }
$image = "$ecrRepository`:$ImageTag"

foreach ($arn in @($appSecretArn, $appDbSecretArn, $migrationSecretArn)) {
    $versions = Invoke-AwsText -Arguments @('secretsmanager', 'describe-secret', '--secret-id', $arn,
        '--region', $region, '--profile', $profile, '--query', 'VersionIdsToStages', '--output', 'json')
    if ($LASTEXITCODE -ne 0 -or -not $versions -or $versions -eq 'null' -or $versions -notmatch 'AWSCURRENT') {
        throw "Secrets Manager object has no AWSCURRENT version: $arn. Populate it with the documented JSON fields before deploying. No secret values were read."
    }
}

$bucketName = (& terraform "-chdir=$terraformRoot" output -raw uploads_bucket_name).Trim()
if ($LASTEXITCODE -ne 0 -or -not $bucketName) { throw 'Could not read the existing uploads bucket name from Terraform output.' }
$configYaml = Get-Content -LiteralPath (Join-Path $kubeRoot 'configmap.s3.yaml.tftpl') -Raw
$configYaml = $configYaml.Replace('${uploads_bucket}', $bucketName)
if ($configYaml.Contains('${uploads_bucket}')) { throw 'The uploads bucket placeholder was not rendered.' }
$ownerYaml = ConvertTo-Json -InputObject $AppOwner -Compress
$configYaml = $configYaml.Replace('APP_OWNER: "Set your name and student ID"', "APP_OWNER: $ownerYaml")

$albManifest = Get-Content -LiteralPath (Join-Path $kubeRoot 'eks-alb.yaml.tftpl') -Raw
$albManifest = $albManifest.Replace('__PUBLIC_SUBNET_A__', 'subnet-04f44ab1f49e4cb74').Replace('__PUBLIC_SUBNET_B__', 'subnet-0874dfd657fb23a6d')
$baseManifest = (Get-Content -LiteralPath (Join-Path $kubeRoot 'base.yaml') -Raw).Replace('REPLACE_WITH_IMMUTABLE_IMAGE', $image)
$baseManifest = $baseManifest.Replace('REPLACE_WITH_APP_SECRET_ARN', $appSecretArn).Replace('REPLACE_WITH_APP_DB_SECRET_ARN', $appDbSecretArn).Replace('REPLACE_WITH_DB_HOST', $dbHost)
if ($baseManifest.Contains('REPLACE_WITH_IMMUTABLE_IMAGE')) { throw 'The application image placeholder was not rendered.' }
if ($baseManifest -match 'REPLACE_WITH_(APP_SECRET_ARN|APP_DB_SECRET_ARN|DB_HOST)') { throw 'One or more runtime config placeholders were not rendered.' }
$migrationManifest = (Get-Content -LiteralPath (Join-Path $kubeRoot 'migrate-job.yaml.tftpl') -Raw).Replace('REPLACE_WITH_IMMUTABLE_IMAGE', $image)
$migrationManifest = $migrationManifest.Replace('REPLACE_WITH_MIGRATION_SECRET_ARN', $migrationSecretArn).Replace('REPLACE_WITH_DB_HOST', $dbHost)
if ($migrationManifest -match 'REPLACE_WITH_(IMMUTABLE_IMAGE|MIGRATION_SECRET_ARN|DB_HOST)') { throw 'One or more schema migration placeholders were not rendered.' }

Write-Host 'Applying namespace and rendered ConfigMap.'
Invoke-KubectlInput -Arguments 'apply -f -' -InputText '{"apiVersion":"v1","kind":"Namespace","metadata":{"name":"internship-offers"}}'
Invoke-KubectlInput -Arguments 'apply -f -' -InputText $configYaml

Write-Host 'Applying EKS Auto Mode ALB classes and application resources.'
Invoke-KubectlInput -Arguments 'apply -f -' -InputText $albManifest
Invoke-KubectlInput -Arguments 'apply -f -' -InputText (Get-Content -LiteralPath (Join-Path $kubeRoot 'eks-serviceaccount.yaml') -Raw)
kubectl --context $context -n internship-offers delete job internship-offers-schema-migrate --ignore-not-found | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'Could not clear the previous completed schema migration Job.' }
Invoke-KubectlInput -Arguments 'apply -f -' -InputText $migrationManifest
kubectl --context $context -n internship-offers wait --for=condition=complete job/internship-offers-schema-migrate --timeout=180s | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'Schema migration Job did not complete; inspect its pod logs without printing secret values.' }
Invoke-KubectlInput -Arguments 'apply -f -' -InputText $baseManifest
kubectl --context $context wait --for=condition=Established crd/servicemonitors.monitoring.coreos.com --timeout=180s | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'CloudWatch Observability ServiceMonitor CRD is unavailable; ensure its EKS add-on is active.' }
kubectl --context $context -n internship-offers apply -f (Join-Path $kubeRoot 'servicemonitor.yaml') | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'Could not apply the CloudWatch Prometheus ServiceMonitor.' }
kubectl --context $context -n internship-offers rollout restart deployment/internship-offers | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'Could not restart the application to reload ConfigMap values.' }

kubectl --context $context -n internship-offers rollout status deployment/internship-offers --timeout=240s
if ($LASTEXITCODE -ne 0) { throw 'Deployment did not become ready. Inspect kubectl get pods/events; secret values were not printed.' }
kubectl --context $context -n internship-offers get pods -o wide | Out-Host
kubectl --context $context -n internship-offers get hpa,pdb,ingress | Out-Host

$hostname = $null
for ($attempt = 0; $attempt -lt 60; $attempt++) {
    $hostname = kubectl --context $context -n internship-offers get ingress internship-offers -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
    if ($hostname) { break }
    Start-Sleep -Seconds 5
}
if (-not $hostname) { throw 'Ingress was created, but ALB hostname is not available yet. Check EKS Auto Mode events and subnet tagging.' }
Write-Host "ALB hostname: $hostname"
Write-Host "Ready endpoint: http://$hostname/readyz"
Write-Host "Health endpoint: http://$hostname/healthz"
Write-Host 'This script does not configure TLS; use HTTPS only after an ACM certificate and listener are configured.'
