# EKS demonstration deployment

The active managed cluster is `ci-akim-eks` in `eu-central-1`. This adds an
isolated Terraform stack in `deploy/aws/eks-app`; it does not manage the
pre-existing VPC, NAT, PostgreSQL, or their Terraform state.

## Live components

- An ECR repository with immutable image tags and scan-on-push.
- Two ARM64 EKS managed Spot workers, one in each existing application subnet
  and Availability Zone. They have encrypted 20 GiB gp3 roots and IMDSv2
  required. A Spot interruption can temporarily reduce capacity; the minimum
  group size is two and Kubernetes schedules at least two app replicas across
  zones.
- Conventional EKS add-ons `vpc-cni`, `kube-proxy`, and `coredns` for the
  managed node group, plus EKS Pod Identity Agent. These add-ons are tracked in
  the isolated Terraform state.
- A Pod Identity role limited to the two existing Secrets Manager secrets,
  bucket health/list calls, and object read/write under `items/*` in the
  existing private uploads bucket.
- EKS Auto Mode ALB Ingress. It registers and removes Pod IP targets using
  Kubernetes endpoints. No AWS Load Balancer Controller or extra controller
  IAM role is installed. The ALB checks `/readyz`.

The EKS control plane and Auto Mode system node are pre-existing. The worker
group uses Spot vCPU quota, separately from the account's eight On-Demand
Standard vCPUs. It does not require downsizing NAT or PostgreSQL. The demo ALB
is internet-facing and HTTP-only; no ACM certificate/TLS listener is included.
The API endpoint was observed with public CIDR `0.0.0.0/0`; restrict it to the
presenter's IP as a separate, carefully planned change after verifying access.

The EKS standard-support control-plane fee alone is about $0.10/hour (roughly
$73 per 730-hour month); Auto Mode adds its own management fee on Auto Mode
compute. EC2, EBS, Spot worker, public IPv4, ALB, and data transfer charges are
additional. This architecture cannot fit the $15/month cap while the cluster
remains active, even before the demo ALB is created.

## Build and publish

Use a unique tag because ECR tags are immutable. From the repository root:

```powershell
./scripts/publish-eks-image.ps1 -ImageTag "demo-$(Get-Date -Format yyyyMMdd-HHmmss)"
```

On this Windows machine, the Docker Desktop credential helper failed to save
the ECR login token. The script uses a temporary `DOCKER_CONFIG` containing
Docker's base64 auth format, never prints the token, and deletes the auth file
in `finally`. Do not commit or print the token. The published image for this
demo is recorded in the deployment report/terminal output.

## Required secrets and deployment

The application, app-only database runtime, and migration-only database
runtime secrets must have `AWSCURRENT` versions before deployment. The app role
reads only its `app_rw` credential; a separate one-shot migration role reads
the admin credential and restricted app login needed for grants on legacy
app-owned tables. Neither workload can retrieve the full database
bootstrap secret or other role passwords.

Populate the application secret with JSON containing a `secret_key` of at
least 32 characters. Populate the existing database secret using the schema
in [the M3 runbook](m3-postgres.md); `app_rw_password` must match the active
PostgreSQL role. After applying the EKS app Terraform stack, project only that
field into the app-only secret:

```powershell
./scripts/sync-app-db-secret.ps1
```

The script uses an ACL-restricted temporary file, suppresses values, and
removes the file on exit. The init container fetches the two runtime values
through Pod Identity and writes them to a memory-backed volume, not etcd.

Once both versions exist, run from the repository root, substituting your
actual name/student ID and the immutable image tag:

```powershell
./scripts/deploy-eks.ps1 `
  -AppOwner 'Akim Shakirov (S23070455)' `
  -ImageTag 'demo-YYYYMMDD-HHMMSS'
```

The script uses only the `ci-akim-eks` context. It verifies the application,
app-only database, and migration-only database Secrets Manager objects have an
`AWSCURRENT` version without reading their values. It then applies Namespace,
rendered bucket ConfigMap, Auto Mode Ingress classes, a one-shot admin migration
Job, and the app manifests with ADOT Python tracing annotation. It waits for the
Deployment rollout and reports the ALB hostname. The CloudWatch Observability
add-on does not provide the Prometheus Operator ServiceMonitor CRD, so the
deploy path does not apply `servicemonitor.yaml`. It does not configure TLS.

## GitHub Actions variables

After applying `deploy/aws/eks-app` and running the secret sync script, add
these repository variables to GitHub. Do not create GitHub long-lived AWS keys
or place passwords in variables or Actions secrets.

| Variable | Source |
|---|---|
| `AWS_DEPLOY_ROLE_ARN` | Terraform output `github_actions_deploy_role_arn` |
| `ECR_REPOSITORY_URI` | Terraform output `ecr_repository_url` |
| `EKS_CLUSTER_NAME` | `ci-akim-eks` |
| `UPLOADS_BUCKET_NAME` | M2 output `uploads_bucket_name` |
| `APP_OWNER` | `Akim Shakirov (S23070455)` |
| `APP_SECRET_ARN` | M2 output `application_secret_arn` |
| `APP_DB_SECRET_ARN` | EKS output `app_database_runtime_secret_arn` |
| `APP_MIGRATION_SECRET_ARN` | EKS output `app_database_migration_secret_arn` |
| `DB_HOST` | M3 output `postgres_primary_private_ip` |

Before CI deploy is enabled, create the cluster-scoped Namespace and Auto Mode
IngressClass once using the operator identity. CI's EKS access is limited to
the `internship-offers` namespace. Pushes to `main` run lint/tests,
secret/dependency/IaC/image scans, immutable ECR publish, schema migration, app
apply and rollout wait. Workflow dispatch runs the rollback job.

The deploy job configures `kubectl`, then adds only that GitHub-hosted runner's
detected outbound IPv4 `/32` to the EKS public API allowlist. It waits for the
EKS update, deploys, and removes only that temporary CIDR in an `always()`
cleanup step, preserving other currently configured CIDRs. The GitHub deploy
role therefore has `eks:UpdateClusterConfig` on this cluster, conditioned on
public and private API access remaining enabled, plus `eks:DescribeUpdate`.
Concurrent deploy jobs for this cluster are serialized. If a runner is
forcibly terminated before cleanup, inspect the allowlist from the operator's
AWS CLI session and remove any stale runner `/32` while preserving the
operator CIDR:

```powershell
aws eks describe-cluster --name ci-akim-eks --region eu-central-1 --profile terraform --query 'cluster.resourcesVpcConfig.publicAccessCidrs' --output table
```

Do not widen the endpoint to `0.0.0.0/0` to fix CI connectivity.

## Verification

```powershell
kubectl --context ci-akim-eks get nodes -o wide
kubectl --context ci-akim-eks -n internship-offers get pods -o wide
kubectl --context ci-akim-eks -n internship-offers get hpa,pdb,ingress
kubectl --context ci-akim-eks get endpointslice -n internship-offers
kubectl --context ci-akim-eks get apiservice v1beta1.metrics.k8s.io
kubectl --context ci-akim-eks top pods -n internship-offers
$hostName = kubectl --context ci-akim-eks -n internship-offers get ingress internship-offers -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
Invoke-WebRequest "http://$hostName/healthz"
Invoke-WebRequest "http://$hostName/readyz"
$albArn = aws elbv2 describe-load-balancers --region eu-central-1 --profile terraform --query "LoadBalancers[?DNSName=='$hostName'].LoadBalancerArn | [0]" --output text
$targetGroupArn = aws elbv2 describe-target-groups --load-balancer-arn $albArn --region eu-central-1 --profile terraform --query 'TargetGroups[0].TargetGroupArn' --output text
aws elbv2 describe-target-health --target-group-arn $targetGroupArn --region eu-central-1 --profile terraform
```

If the ingress does not expose the target group ARN as an annotation, use the
AWS CLI to list target groups by the ALB name and inspect the one whose targets
are the two Pod IPs. Do not treat a provisioned ALB as healthy until both Pod
targets report `healthy` and `/readyz` succeeds through the public hostname.

After the demonstration, scale the managed node group to zero or delete only
the EKS application extension stack after reviewing its Terraform plan. Keep
the EKS cluster and M2/M3 resources. Deleting the isolated Terraform stack
would also remove ECR, Pod Identity resources, and the Spot node group; retain
the ECR repository if the image is needed for grading.
