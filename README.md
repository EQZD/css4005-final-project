# campus-app — final project template

> **CSS4005 Cloud Infrastructure Construction — Final Project template (Narxoz University).** Click **“Use this template”** to create your own public repo.
> Assignment: [final-project.pdf](https://weeebdev-edu.github.io/css4005/pdfs/final-project.pdf) · Rubric: [final-project-rubric.pdf](https://weeebdev-edu.github.io/css4005/pdfs/final-project-rubric.pdf) · Report template: [final-project-report-template.pdf](https://weeebdev-edu.github.io/css4005/pdfs/final-project-report-template.pdf) · Free tier guide: [free-tier-guide.pdf](https://weeebdev-edu.github.io/css4005/pdfs/free-tier-guide.pdf)


A small, production-shaped web service that you **deploy and operate** for your
final project. The app is done for you, already observable and configurable.
Your job is everything around it: infrastructure, containers, orchestration,
CI/CD, secrets, monitoring, logging, security and the database.

Click **Use this template** to create your own repository (public, so it works
as a portfolio). Read your course's final-project assignment for the exact
requirements and your personal variant.

The current evidence-based report draft is [REPORT.md](REPORT.md). It marks
unrun operational drills and evidence gaps explicitly; complete those items
before exporting the final report PDF.

## What the app does

- Stores **items** (title, description) in a relational database:
  **PostgreSQL** or **MySQL**.
- Stores **attachments** in object storage: a local folder, **Amazon S3** or
  **Google Cloud Storage**.
- Optionally records every write as an event in **ClickHouse** (analytics).
- Exposes **health checks**, **Prometheus metrics** and **JSON logs**.
- Has a **password policy checker** you can use in your security checks.

## Run it locally (5 minutes)

You need Docker with Compose.

```bash
cp .env.example .env            # edit the values; never commit .env
docker compose up --build       # app + PostgreSQL
curl localhost:8000/readyz      # {"ready":true,...}
curl -X POST localhost:8000/api/items -H 'content-type: application/json' -d '{"title":"hello"}'
```

Other local setups:

```bash
# MySQL instead of PostgreSQL: switch DB_URL in .env to the mysql line, then
docker compose --profile mysql up --build
# ClickHouse analytics: uncomment CLICKHOUSE_URL in .env, then
docker compose --profile clickhouse up --build
# Prometheus (:9090) + Grafana (:3000, admin / GRAFANA_ADMIN_PASSWORD) with a ready dashboard
docker compose --profile monitoring up --build
# Port already taken on your machine? APP_PORT=8080 GRAFANA_PORT=3300 docker compose ...
```

Run the tests and the linter without Docker:

```bash
make venv && make test && make lint
```

## Configuration (environment variables)

Every setting is an environment variable. **Any secret can instead be read from
a file**: set `NAME_FILE=/path/to/file` (this is how Kubernetes and Docker
secrets are mounted).

| Variable | Required | Example / default | Meaning |
|---|---|---|---|
| `SECRET_KEY` | **yes** | 48 random chars | App secret. The app refuses to start if it's missing or shorter than 32 characters. |
| `DB_URL` | **yes** | `postgresql+psycopg://app_rw:${DB_PASSWORD}@db:5432/campus` | Database. Use `mysql+pymysql://...` for MySQL. |
| `DB_PASSWORD` | if `DB_URL` has `${DB_PASSWORD}` | from your secret manager | Filled into `DB_URL` and URL-encoded by the app. |
| `CLICKHOUSE_URL` | no | `clickhouse://analytics:PW@clickhouse:8123/campus` | Enables the ClickHouse events table. |
| `STORAGE_BACKEND` | no | `local` · `s3` · `gcs` | Where attachments go. |
| `BUCKET` | for s3/gcs | `ivanov-230103-files` | Bucket name (or a folder for `local`). |
| `APP_NAME` | no | `campus-app` | Shown on the home page. |
| `APP_OWNER` | no | `Ivanov Ivan (230103001)` | **Put your name and ID here.** Shown on `/` and `/info`. |
| `APP_VERSION`, `GIT_SHA` | no | set by your CI | Shown on `/info`; useful to prove which release is running. |
| `LOG_LEVEL`, `LOG_FORMAT` | no | `INFO`, `json` | Logging. Keep JSON in production. |
| `PASSWORD_MIN_LENGTH` | no | `15` | Used by the password checker; symbols are not required by this variant. |

Cloud credentials are **not** configured here. boto3 (AWS) and
google-cloud-storage (GCP) use their default credential chains: an instance
role or service account in the cloud, `AWS_ENDPOINT_URL` for local emulators.
Never put access keys in the image, the repo or `.env` files you commit.

## Endpoints

| Method & path | What it does |
|---|---|
| `GET /` | HTML page with app name, owner, version and the host that served it |
| `GET /info` | JSON: version, git sha, hostname, db engine, storage backend |
| `GET /healthz` | Liveness: the process is up (no dependencies checked) |
| `GET /readyz` | Readiness: database and storage reachable, else **503** |
| `GET /metrics` | Prometheus: `http_requests_total`, `http_request_duration_seconds`, `items_total`, `db_up` |
| `GET/POST /api/items` | List (with `limit`, `offset`) / create items |
| `GET/PUT/DELETE /api/items/{id}` | Read / update / delete one item |
| `POST/GET /api/items/{id}/attachment` | Upload / download a file (multipart field `file`, max 10 MB) |
| `POST /api/admin/check-password` | `{"password": "..."}` → which policy rules pass |

Interactive API docs: `http://localhost:8000/docs`.

## What's in the repo

```
app/                 the service (FastAPI, SQLAlchemy, prometheus-client)
app/sql/             EXAMPLE least-privilege roles for PostgreSQL / MySQL, ClickHouse DDL
tests/               pytest suite (uses SQLite, no services needed)
Dockerfile           multi-stage, non-root, with HEALTHCHECK
compose.yaml         LOCAL development only
deploy/local/        Prometheus + Grafana config for the local monitoring profile
.github/workflows/   ci.yml: tests/scans, ARM64 image pipeline, OIDC deploy and rollback
docs/                architecture, ADRs, deployment and evidence runbooks
```

## What is deliberately left for you

The template stops at "runs on my laptop". Your project adds, depending on your
course and variant:

- **Infrastructure as code** (Terraform) for your cloud: AWS **or** GCP.
- **Networking**: your own VPC, subnets and firewall rules; the database is
  never reachable from the internet.
- **Orchestration**: Kubernetes manifests or a Helm chart (Deployment,
  Service, Ingress, probes using `/healthz` and `/readyz`, resource limits,
  autoscaling), or the platform your variant requires.
- **Database**: your own PostgreSQL / MySQL (and ClickHouse if your variant
  has it) with separate roles (`admin`, `app_rw`, `app_ro`), a password policy
  and backups. Start from `app/sql/`, then harden it.
- **Secrets**: a cloud secret manager (AWS Secrets Manager / SSM Parameter
  Store, or GCP Secret Manager), delivered to the app as env vars or files.
- **CI/CD**: `.github/workflows/ci.yml` runs lint/tests and secret, dependency,
  IaC and image scans, then publishes an immutable image using GitHub OIDC and
  deploys it. Rollback is a manual workflow dispatch.
- **Monitoring and logging**: scrape `/metrics`, dashboards, alert rules,
  central collection of the JSON logs.

Keep the app code mostly as it is: you're graded on how you build, ship, secure
and run it, not on new features.

## AWS Terraform ingress modes

Terraform is in [`deploy/aws/terraform`](deploy/aws/terraform). It has two mutually exclusive ingress modes and defaults to the economical one. Review a plan before applying it; the commands below do not create or delete AWS resources.

### Economical mode (default)

`enable_alb=false` creates no ALB, target group, or ALB listener. The NAT instance remains the private-subnet egress path. Enable its public Nginx reverse proxy only when deliberately using the economical ingress path; without it, public port 80 remains closed.

```powershell
Set-Location deploy/aws/terraform
terraform plan -var='enable_alb=false' -var='enable_nat_public_proxy=true' -var='nginx_upstream=10.126.11.10:32080'
```

Do not expose application port 8000 publicly. In this mode the app ingress port is allowed only from the NAT-instance Nginx security group. The current NAT size is `t4g.small`; it remains a single point of failure and is not equivalent to multi-AZ ALB availability. Stopping it removes private-subnet internet egress as well as this ingress path.

`nginx_tls_enabled=true` opens port 443 only for an already provisioned certificate/key at the configured instance paths. This Terraform configuration does not provision those files or claim that TLS is ready.

### Demonstration / R5 mode

Use this only for a short integration-test or demonstration window. `enable_alb=true` creates an ALB in the two public subnets, an `ip` target group, an HTTP listener, and health checks on `/readyz`.

```powershell
Set-Location deploy/aws/terraform
terraform plan -var='enable_alb=true'
```

The target group is deliberately left for Kubernetes integration: register reachable ingress/pod IP targets through AWS Load Balancer Controller or another documented k3s workflow. Verify target health, `/readyz`, a pod loss, and a node loss after suitable workload replication is deployed.

For ALB HTTPS, first obtain an issued ACM certificate for an owned domain in `eu-central-1`, then inspect a plan with:

```powershell
terraform plan -var='enable_alb=true' -var='acm_certificate_arn=arn:aws:acm:eu-central-1:ACCOUNT:certificate/CERTIFICATE-ID'
```

Without an owned domain and issued certificate, no ACM certificate, HTTPS listener, or TCP/443 ALB security-group rule is created, and HTTPS must not be presented as complete.

### Cost warning

The $15/month figure is a budget cap, not a guarantee. The always-on k3s
server/workers plus NAT and EBS exceed it. Use this as a short demonstration
window. Afterwards remove k3s EC2 instances, EBS volumes, NAT, public IPv4,
ALB/listeners/target groups and temporary S3 resources; stopping instances does
not remove all billable resources. See [`ADR-001`](docs/adr/ADR-001-cost-optimized-ingress.md).

## k3s on EC2

[`deploy/aws/terraform/k3s.tf`](deploy/aws/terraform/k3s.tf) is opt-in
(`enable_k3s=false` by default) and creates one private k3s server plus one
private worker in each app AZ. It is an economical **single-control-plane**
design, not a HA control plane; see [ADR-002](docs/adr/ADR-002-k3s-ec2.md).
The app manifests are in [`deploy/kubernetes`](deploy/kubernetes).

Before any apply, build and publish an ARM64-compatible immutable image, create
the bootstrap token outside Terraform, and create the application secret only
from your terminal (do not commit either value):

```powershell
$bytes = [byte[]]::new(32); [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes); $token = [Convert]::ToBase64String($bytes)
aws ssm put-parameter --name /css4005/k3s/token --type SecureString --value $token --overwrite --region eu-central-1
```

Copy the Secret template to the ignored local path, replace every placeholder
in the copy, and apply only the local file. Never apply the example unchanged:

```powershell
Copy-Item deploy/kubernetes/secret.example.yaml deploy/kubernetes/secret.local.yaml
# Edit deploy/kubernetes/secret.local.yaml locally, then apply it below.
```

Before planning k3s, provide the name of an existing private S3 bucket:

```powershell
terraform plan -var='enable_k3s=true'
```

Render the non-secret ConfigMap from the Terraform output. These commands are
run from the repository root and do not print credentials:

```powershell
terraform -chdir=deploy/aws/terraform output -raw kubernetes_s3_configmap_yaml `
  | Set-Content -Encoding utf8 deploy/kubernetes/configmap.s3.rendered.yaml
```

Replace `REPLACE_WITH_IMMUTABLE_IMAGE` in `base.yaml`, then apply manifests in
this order so the Namespace exists before namespaced resources:

```powershell
kubectl apply -f deploy/kubernetes/namespace.yaml
kubectl apply -f deploy/kubernetes/configmap.s3.rendered.yaml
kubectl apply -f deploy/kubernetes/secret.local.yaml
kubectl apply -f deploy/kubernetes/base.yaml
```

`base.yaml` contains no Namespace, ConfigMap, or Secret, so reapplying it cannot
overwrite the bucket name or application credentials. The Namespace is defined
only in `namespace.yaml`.
The economic Nginx mode needs a reachable private Traefik NodePort endpoint
(`worker-private-ip:32080`) in `nginx_upstream`; select a healthy worker and
update it after a worker loss. This remains a single-proxy limitation.

```powershell
kubectl -n internship-offers get deploy,pods,hpa,ingress
kubectl -n internship-offers get pods -o wide
kubectl -n internship-offers delete pod -l app.kubernetes.io/name=internship-offers
kubectl -n internship-offers run load --rm -it --image=busybox:1.36 -- /bin/sh -c 'while true; do wget -qO- http://internship-offers:8000/readyz; done'
```

For `enable_alb=true`, install AWS Load Balancer Controller with the documented
node IAM policy, replace `REPLACE_WITH_TERRAFORM_alb_target_group_arn` in
`alb-targetgroupbinding.yaml`, and apply it. Verify, rather than assume,
registration:

```powershell
aws elbv2 describe-target-health --target-group-arn <terraform-output-arn> --region eu-central-1
```

Only `healthy` targets and a successful `GET /readyz` via the ALB demonstrate
the ALB path. Drain one worker only after confirming capacity on the remaining
nodes, then repeat the endpoint and target-health checks.

## Milestone M2: network, bastion-less access, bucket and secrets

The M2 Terraform stack creates the `10.126.0.0/16` VPC, two-AZ public/app/DB
subnets, an Internet Gateway, route tables and associations. Private app and DB
subnets use the existing NAT instance for outbound HTTPS, so Systems Manager
traffic does not require SSH, a bastion, or port 22. The NAT and optional k3s
node instance profiles use `AmazonSSMManagedInstanceCore`; the app security
group has no public SSH ingress.

Terraform creates a unique private uploads bucket with S3 Block Public Access,
AES256 server-side encryption and versioning. The bucket name is available as:

```powershell
terraform -chdir=deploy/aws/terraform output -raw uploads_bucket_name
```

Terraform creates only Secrets Manager metadata for the application and
database. Secret values are intentionally not managed by Terraform. Before the
first deployment, prepare local files outside Git and populate them manually:

```powershell
aws secretsmanager put-secret-value `
  --secret-id (terraform -chdir=deploy/aws/terraform output -raw application_secret_arn) `
  --secret-string file://secrets/application.json `
  --region eu-central-1

aws secretsmanager put-secret-value `
  --secret-id (terraform -chdir=deploy/aws/terraform output -raw database_secret_arn) `
  --secret-string file://secrets/database.json `
  --region eu-central-1
```

Do not commit those files. Terraform outputs expose only bucket name and secret
ARNs, never secret values. The EKS application Pod Identity role can retrieve
the application secret and a separate app-only database runtime secret; it
cannot read the full database bootstrap secret containing admin, read-only, and
replication credentials. A separate one-shot migration identity reads only
the migration secret containing the admin and restricted app credentials. Object access is scoped
to the uploads bucket's `items/*` prefix. After applying the EKS app stack, run
`./scripts/sync-app-db-secret.ps1` to copy only the `app_rw_password` and
`admin_password` fields to separate runtime secrets through ACL-restricted
temporary files.

## Milestone M3: self-hosted PostgreSQL

M3 adds an opt-in PostgreSQL 15 primary and asynchronous standby in the two
existing private DB subnets. It reuses the M2 DB security group, Database
Secret and uploads bucket. Both nodes use SSM, encrypted EBS, IMDSv2, no public
IP and no SSH. See [`docs/m3-postgres.md`](docs/m3-postgres.md) for the secret
JSON schema, role policy, deployment sequence, replication and lag checks,
S3/WAL backup retention, isolated restore test, manual failover drill, RPO/RTO
measurement, and managed-vs-self-hosted comparison. The architecture decision
is in [`ADR-003`](docs/adr/ADR-003-self-hosted-postgresql.md).

`enable_m3_postgres` defaults to `false`. Before enabling it, populate the
existing Secrets Manager database secret with the four unique passwords
(minimum 15 characters) described in the runbook; do not put secret values in
Terraform variables, outputs, user data or Git. Preview with:

```powershell
terraform -chdir=deploy/aws/terraform plan -var='enable_m3_postgres=true'
```

The deployment is not automatic HA: standby promotion requires fencing the old
primary, updating the application DB endpoint, and measuring the full outage to
application recovery. RPO 15 minutes and RTO 30 minutes are targets to verify
with the documented tests, not claims of successful tests. Two always-on DB
instances and their storage exceed the $15/month cap; remove M3 compute after a
short demonstration while retaining required backups.

## Managed Kubernetes demonstration

The selected personal variant requires managed Kubernetes. The existing EKS
cluster now has a two-AZ ARM64 Spot worker group, ECR image repository, scoped
Pod Identity access to the existing uploads bucket, and native EKS Auto Mode
ALB ingress. See [`docs/eks-demo.md`](docs/eks-demo.md) for the deployment
sequence, current cluster constraints, secret prerequisites, verification
commands, and cleanup guidance. See [the architecture and six-pillar map](docs/architecture.md),
[ADRs](docs/adr), and [report evidence checklist](docs/final-report-evidence.md).
Deployment requires three populated runtime Secrets Manager values and the
existing database secret to match the active PostgreSQL roles. Restore,
failover, rollback, failure drills, HTTPS and final report evidence still need
live completion; they are not inferred from code.
