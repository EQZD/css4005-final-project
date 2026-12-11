# EKS API access and system-node placement

## API endpoint recovery

The live cluster keeps both private and public API access enabled. On 11 Dec 2026 the public CIDR was limited to the operator address `178.88.24.205/32`. The setting was changed with AWS CLI because this repository reads the cluster through an EKS data source; the endpoint CIDR is not managed by the EKS extension Terraform stack.

If the operator's public IP changes, obtain the new address and update the allowlist from the same AWS profile. This AWS API path is the recovery path if `kubectl` can no longer reach the endpoint.

```powershell
$profile = 'terraform'
$region = 'eu-central-1'
$cluster = 'ci-akim-eks'
$publicIp = (Invoke-RestMethod -Uri 'https://checkip.amazonaws.com').Trim()

aws sts get-caller-identity --profile $profile
aws eks update-cluster-config `
  --name $cluster `
  --region $region `
  --profile $profile `
  --resources-vpc-config "endpointPublicAccess=true,endpointPrivateAccess=true,publicAccessCidrs=$publicIp/32"
```

The update is asynchronous. Check it with `aws eks describe-update`, then verify the CIDR and test `kubectl get nodes`. Do not restore `0.0.0.0/0` as a routine recovery step.

## Auto Mode system node placement finding

The system NodePool references the EKS-managed `NodeClass` named `default`. Its live `subnetSelectorTerms` explicitly include all four private application and database subnet IDs. The system node was therefore eligible to launch in a DB subnet and is currently observed in DB subnet B (`10.126.22.69`). This is the cause, not an intentional database-tier design justification.

The node and NodeClass are EKS-managed. Do not delete the node or patch the managed NodeClass ad hoc. A reviewed change must constrain system capacity to the two app subnet IDs, preserve at least one healthy system node during migration, and verify CoreDNS, metrics-server, and application readiness after the replacement node registers. The placement remains open until that change is performed and verified.
