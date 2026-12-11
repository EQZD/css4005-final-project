# CSS4005 Final Project Report — Internship Offers

**Draft for evidence review — 11 December 2026.** This report separates code
that exists, live state observed during checks, and required drills that have
not been run. Do not submit the remaining `[EVIDENCE REQUIRED]` items as proven.

## 0. Cover

| Field | Value |
|---|---|
| Student | Akim Shakirov — S23070455 |
| Course / stream | CSS4005-ENG-2 |
| Track | AWS, own account |
| Region / zones | `eu-central-1`; `eu-central-1a`, `eu-central-1b` |
| Repository | <https://github.com/EQZD/css4005-final-project> |
| Demo video | Not recorded |
| Submission date | 11 December 2026 |

## 1. Variant applied

| Field | My value | Where it is applied / evidence |
|---|---|---|
| theme | Internship offers | `APP_NAME` in ConfigMap; live ConfigMap observed in namespace `internship-offers` |
| resource_prefix | `ci-akim-shakirov-7864` | Terraform resource names and `Project` tags; ECR and EKS node group names |
| vpc_cidr | `10.126.0.0/16` | `deploy/aws/terraform/variables.tf`; subnet locals in `main.tf` |
| traffic_pattern | spiky | HPA targets CPU 60%; node group is currently fixed at two Spot nodes; load test still required |
| rpo | 15 minutes | WAL archive timeout 60 seconds, streaming replication, hourly backup scripts; measured RPO evidence still required |
| rto | 30 minutes | Manual failover and restore runbooks; measured drill evidence still required |
| monthly_budget_usd | $15 | `deploy/aws/terraform/budget.tf`; budget and email subscription are in plan but not yet applied |
| db_engine | PostgreSQL | PostgreSQL 15 bootstrap templates and live primary/replica EC2 instances |
| clickhouse_required | no | No ClickHouse node or `CLICKHOUSE_URL` is configured |
| cluster | managed-k8s-if-credits | Existing EKS cluster `ci-akim-eks`, status `ACTIVE`; extension stack in `deploy/aws/eks-app` |
| hpa_cpu_target | 60% | Live HPA reports `3%/60%`, two replicas |
| password_min_length | 15 | Application checker, DB password hook template, and CI test code |
| password_require_symbol | no | Application policy and variant test |
| alert_cpu_pct | 80% | EKS CloudWatch alarm definitions in Terraform; creation and notification test pending |
| alert_5xx_per_min | 10 | EKS CloudWatch alarm definition; creation and notification test pending |
| backup_retention_days | 14 | PostgreSQL script and DLM policy definition; DLM plan is not applied |

## 2. Architecture

### 2.1 Diagram

```mermaid
flowchart LR
    User[Internet user] -->|HTTP 80; HTTPS not configured| ALB[Internet-facing ALB\nEKS Auto Mode]
    ALB -->|IP targets :8000; /readyz| SVC[Kubernetes Service]
    SVC --> APP[Internship Offers\n2 ARM64 Pods in two AZs]
    subgraph VPC[10.126.0.0/16 — eu-central-1]
      subgraph AZA[eu-central-1a]
        APPA[App subnet 10.126.11.0/24\nSpot worker m7g.medium]
        DB1[DB subnet 10.126.21.0/24\nPostgreSQL primary t4g.small]
      end
      subgraph AZB[eu-central-1b]
        APPB[App subnet 10.126.12.0/24\nSpot worker c7g.medium]
        DB2[DB subnet 10.126.22.0/24\nPostgreSQL replica t4g.small]
        SYS[EKS Auto Mode system node\ncurrently observed in DB subnet]
      end
      DB1 -->|async WAL streaming| DB2
      APP -->|DB 5432| DB1
      APP --> S3EP[Planned S3 Gateway Endpoint]
      DB1 -->|WAL and backups| S3EP
      S3EP --> S3[(Existing private bucket)]
      NAT[NAT EC2 t4g.small\npublic subnet, AZ-a] --> Internet
      APPA --> NAT
      APPB --> NAT
    end
    APP -->|Pod Identity| SM[Secrets Manager]
    DB1 -->|instance profile| SM
    DB2 -->|instance profile| SM
    Ops[Operator] -->|SSM Session Manager; no SSH| DB1
    Ops -->|SSM Session Manager; no SSH| DB2
```

The S3 Gateway Endpoint and its route-table associations are prepared in the
latest Terraform configuration and plan; they are **not yet deployed**. Its
policy permits the existing upload/backup prefixes and the regional ECR image
layer bucket required for private image pulls. The live S3 check currently
uses the NAT path. The single NAT instance is a shared egress point and a
single point of failure.

### 2.2 Shared responsibility

AWS operates the EKS control plane, Availability Zone infrastructure, managed
EKS Auto Mode components, S3 durability, Secrets Manager, and the managed ALB
integration. The project owns VPC route/security design, NAT, EC2 database
installation and patching, database users and grants, replication, backups,
restore/failover procedures, IAM scope, application configuration, workload
security, alert thresholds, deployment automation, and cost control. The
self-hosted database shifts patching, backup validation, promotion, fencing,
and recovery operations to the project operator.

### 2.3 Architecture Decision Records

Four ADRs are in the repository:

1. [ADR-001 — cost-optimized ingress](docs/adr/ADR-001-cost-optimized-ingress.md): one NAT instance, with an ALB demonstration path when enabled.
2. [ADR-002 — k3s on EC2](docs/adr/ADR-002-k3s-ec2.md): records the original cost-based option and its single-control-plane limitation. The active cluster later moved to managed EKS under the selected variant.
3. [ADR-003 — self-hosted PostgreSQL](docs/adr/ADR-003-self-hosted-postgresql.md): two-zone asynchronous replication, S3 WAL/backups, and manual failover.
4. [ADR-004 — managed EKS delivery and observability](docs/adr/ADR-004-managed-eks-delivery-observability.md): EKS Auto Mode, Spot workers, Pod Identity, GitHub OIDC, and CloudWatch integration.

## 3. Networking

| Tier | AZ | CIDR | Route |
|---|---|---|---|
| Public | `eu-central-1a` | `10.126.1.0/24` | Internet Gateway; NAT and ALB subnets |
| Public | `eu-central-1b` | `10.126.2.0/24` | Internet Gateway; ALB subnet |
| App | `eu-central-1a` | `10.126.11.0/24` | NAT default route; planned S3 gateway route |
| App | `eu-central-1b` | `10.126.12.0/24` | NAT default route; planned S3 gateway route |
| DB | `eu-central-1a` | `10.126.21.0/24` | NAT default route; planned S3 gateway route |
| DB | `eu-central-1b` | `10.126.22.0/24` | NAT default route; planned S3 gateway route |

| Rule | Source / destination | Port | Purpose / status |
|---|---|---:|---|
| Public ALB ingress | Internet | TCP 80 | Active application entry point; HTTP only |
| Public ALB ingress | Internet | TCP 443 | No listener/certificate is configured |
| App target ingress | ALB / cluster security path | TCP 8000 | Application Pod target port |
| PostgreSQL ingress | App security group | TCP 5432 | App-to-database connections |
| PostgreSQL replication | DB security group itself | TCP 5432 | Primary/replica streaming |
| SSH | Internet | TCP 22 | No SSH rule; administration is intended through SSM |
| NAT HTTP ingress | Internet | TCP 80 | Still present in AWS according to the refreshed plan; Terraform proposes removal because EKS ALB is the active ingress |

The DB subnets use a stateless NACL with explicit PostgreSQL, HTTPS, and
ephemeral return-traffic rules. The rules are in
`deploy/aws/terraform/main.tf`. The database SG is restricted to app and DB
SG sources. **A DB-port connectivity test from the public internet and public
tier has not been recorded.** The EKS API endpoint is currently public with
`0.0.0.0/0`; restrict it to the presenter's current IP after confirming a
recovery access path.

## 4. Compute, Linux and the Kubernetes cluster

### Live compute snapshot

| Role | Type / architecture | AZ | Placement / current observation |
|---|---|---|---|
| NAT | `t4g.small`, ARM64 | `eu-central-1a` | `10.126.1.92`; root gp3 8 GiB is **unencrypted** |
| PostgreSQL primary | `t4g.small`, ARM64 | `eu-central-1a` | `10.126.21.55`; encrypted 16 GiB root and 30 GiB data EBS |
| PostgreSQL replica | `t4g.small`, ARM64 | `eu-central-1b` | `10.126.22.104`; encrypted 16 GiB root and 30 GiB data EBS |
| EKS managed Spot worker | `m7g.medium`, ARM64 | `eu-central-1a` | `10.126.11.78`; app subnet |
| EKS managed Spot worker | `c7g.medium`, ARM64 | `eu-central-1b` | `10.126.12.102`; app subnet |
| EKS Auto Mode system capacity | `c6g.large`, ARM64 | `eu-central-1b` | `10.126.22.69`; observed in DB subnet, running CoreDNS and metrics-server |

The node group is configured min/desired/max `2/2/2`; it has no automatic
node-scale-out. The capacity plan is a manual node-group size change. Application
pods do not run on the observed Auto Mode system node: both app replicas run on
the two app-subnet workers. The system node's placement in the DB subnet still
needs correction or explicit justification.

### Kubernetes workload

The live cluster `ci-akim-eks` is `ACTIVE`, Kubernetes `1.37`, with an EKS
managed node group spanning the two app subnets. The Deployment has two ready
replicas, Pod requests `100m CPU / 128Mi`, limits `500m / 256Mi`, non-root UID
10001, seccomp `RuntimeDefault`, dropped Linux capabilities, and a memory-backed
volume for runtime secret files. A topology spread constraint distributes
replicas across zones. The Service exposes port 8000; EKS Auto Mode Ingress
registers Pod IP targets with the ALB. Metrics API is available and HPA is
currently `3%/60%` with `2` replicas, min `2`, max `4`.

The liveness endpoint is `/healthz`; readiness is `/readyz`. Recent probe events
show intermittent timeouts because readiness performs a synchronous S3
request. The local fix bounds that S3 health request to one attempt with a
2-second connect timeout and 4-second read timeout, adds an 8-second Kubernetes
readiness timeout, and routes S3 through the planned Gateway Endpoint. These
changes are **not deployed yet**.

The Dockerfile builds a Python 3.12 slim runtime, installs dependencies in a
build stage, runs as UID 10001, and has a `/healthz` container health check. The
live ECR image is ARM64 and tagged `demo-20261210-215445`.

| Evidence item | Status |
|---|---|
| `kubectl get nodes` and pod AZ spread | Observed 11 Dec 2026; capture screenshot/output for submission |
| Two ready app replicas | Observed 11 Dec 2026 |
| Rolling update with zero failed requests | Not run |
| Rollback | Not run |
| Pod deletion/self-heal | Not run as a recorded drill |
| Worker-node failure / zone failure | Not run; do not terminate a node before a recovery plan and remaining capacity are confirmed |
| `systemctl`, `ss -tulpn`, SSM session evidence | Attach from NAT and DB instances; not captured in this report |

## 5. Load balancing and auto scaling

The internet-facing ALB spans the two public subnets and currently listens on
HTTP 80. It uses IP targets on port 8000 and checks `/readyz`. AWS currently
reports both application Pod IP targets healthy. `/healthz` returned HTTP 200;
`/readyz` returned HTTP 200 in 10.6 seconds during this check. Recent Kubernetes
events show readiness timeouts, so sustained readiness is not yet demonstrated.

Pod scaling is configured by the HPA at CPU 60%, with 2–4 replicas. Node capacity
is a fixed two-node Spot group, so node scaling requires a documented manual
capacity change. No load test, scale-out/scale-in graph, zero-error rolling
update, self-healing test, or node/zone failure drill has been recorded.
HTTPS is not configured because there is no owned domain and issued ACM
certificate attached to this ALB.

## 6. Storage

The existing private bucket is
`ci-akim-shakirov-7864-uploads-20261210134637422100000003`. Live AWS checks on
11 December reported versioning `Enabled`, all four S3 Block Public Access
settings `true`, and default SSE-S3 (`AES256`) encryption. The normal Terraform
plan does not propose changing versioning. The lifecycle configuration is
currently a pending plan addition; it has not been applied. The project policy
archives older `items/` objects and expires noncurrent versions.

Application code stores attachments in S3 and returns short-lived presigned
downloads. The feature is implemented; a real upload/download/expiry test has
not been attached. PostgreSQL data is on a separate encrypted 30 GiB gp3 EBS
volume. A 14-day DLM snapshot policy is in Terraform but pending apply. NAT's
8 GiB root volume is currently unencrypted and requires a separately reviewed
replacement plan to correct; do not replace it as part of the database plan.

## 7. Self-hosted database

PostgreSQL 15 is configured with a primary in `eu-central-1a` and a streaming
replica in `eu-central-1b`. The replica bootstrap waits for the primary address
and uses `pg_basebackup`; the primary configures `wal_level=replica`, WAL
archiving to `s3://<bucket>/postgres/wal/`, and a 60-second archive timeout.
Hourly physical and logical backup scripts write under `postgres/`; the
retention code removes current and noncurrent S3 object versions after 14 days.
DLM snapshots are scheduled daily with 14 retained snapshots in Terraform.

The roles are:

| Role | Intended permissions | Required negative evidence |
|---|---|---|
| `admin` | Schema owner/migration actions; not used by the app runtime | Show app role cannot assume/use admin privileges |
| `app_rw` | Application DML. The target code disables runtime schema creation and runs migrations in a one-shot Job with a separate migration identity. | Show denied administrative actions; confirm the deployed image has the migration path |
| `app_ro` | Read-only report access | Show INSERT/UPDATE/DELETE denied |
| `replicator` | PostgreSQL replication protocol only | Show ordinary table writes denied |

The active runtime uses a separate migration Job with migration-only credentials;
the application does not receive the database admin secret. Password checking
is configured for at least 15 characters, with no symbol requirement. The
database hook is built from `passwordcheck.c`. **Live role/grant checks, weak
password rejection in PostgreSQL, replication lag, and archive continuity have
not been recorded.**

The live Deployment still has the previous image/configuration: its ConfigMap
does not set `AUTO_CREATE_SCHEMA`, whose application default is `true`. Existing
tables let the current Pods start, but the runtime schema-creation path and the
`app_rw` CREATE grant have not been tested together. The target migration Job
must complete before switching the Deployment to `AUTO_CREATE_SCHEMA=false`.
The live ConfigMap also still shows `APP_OWNER=Akim Shakirov (7864)`, which
reflects the resource-prefix suffix rather than the student ID. Set the GitHub
repository variable `APP_OWNER` to `Akim Shakirov (S23070455)` before the next
deployment.

Backups and replication are designed for a 15-minute RPO, but a design target
is not measured evidence. Restore is operator-driven. Failover is manual:
fence/stop the primary, promote the replica, update the application DB host,
verify writes, and record elapsed time. No automatic failover is claimed.
Restore and failover have not been run or timed; RTO ≤30 minutes is not yet
proven.

| Option | Benefits | Costs / trade-offs | Decision |
|---|---|---|---|
| Self-hosted PostgreSQL on EC2 | Meets the self-hosted R7 requirement; explicit control of replication, roles, disks, WAL, and recovery | Team owns patching, monitoring, backup validation, fencing, promotion, and endpoint changes; two instances and storage cost more than the $15 cap when left running | Selected for the coursework variant |
| Amazon RDS PostgreSQL Multi-AZ | Managed patching, backups, monitoring integration, and managed failover reduce operator work | Higher recurring cost; does not satisfy the rubric's required self-hosted database | Appropriate for production if budget and the rubric permit it |

## 8. Identity and secrets

EC2 uses instance profiles and SSM Session Manager; the Kubernetes app uses
EKS Pod Identity. The app-only DB secret and migration-only secret have been
created and populated from the existing database secret using the local sync
script; values were not printed. The app role policy now permits the app secret
and app-only DB secret, and a separate migration role can read the migration
secret. The currently deployed Pods still need a rollout with the new ARNs.
Until that CI deployment completes, a restarted old Pod may still request the
previous full DB secret and fail. Do not claim the live workload has completed
the split until its new Pods are observed ready.

PostgreSQL bootstraps fetch the existing database secret through their instance
role. Terraform references secret metadata and ARNs, not plaintext values.
No credentials are intentionally placed in Git, image layers, user data, or
Terraform outputs. The local Terraform state is not committed; its storage
encryption and backup controls need to be documented.

The app IAM policy limits S3 access to the existing bucket and `items/*`; the
database role limits backup access to `postgres/*`. The new S3 endpoint policy
is a bucket/prefix boundary in addition to those IAM policies. The latest
completed GitHub workflow ran Gitleaks over full history successfully.

Rotation plan: create a new `app_rw` password in Secrets Manager, update the
PostgreSQL login, publish the app-only secret version, roll the Deployment,
verify readiness, then revoke the old password. A rotation drill has not been
performed.

## 9. Containers and CI/CD

The application image is in ECR with immutable tags and scan-on-push enabled.
The live Deployment uses `demo-20261210-215445`. The local workflow definition
now includes lint/tests, dependency and secret scanning, Terraform validation,
IaC/image scanning, ARM64 build, immutable ECR push, migration, deployment, and
rollout wait; it uses GitHub OIDC and has a manual rollback job.

The latest full workflow, [run 48694244026](https://github.com/EQZD/css4005-final-project/actions/runs/48694244026),
passed quality, Gitleaks, dependency audit, Terraform validation, Trivy IaC scan,
ARM64 build, and image scan. After the GitHub OIDC role and repository variables
were configured, Docker initially received HTTP 403 on an ECR manifest `HEAD`.
The cause was the missing repository-scoped `ecr:BatchGetImage` permission; it
has since been added to the Terraform policy and applied. A retry published
immutable image tag `66de18606f31774cdd4b36dbde06dd44c396fc07`, confirmed in ECR.
The deploy job checked out the repository and applied the rendered ConfigMap,
but the schema migration failed because the primary had no `pg_hba.conf` entry
for `admin` from the EKS app subnets. Two SCRAM rules were added to the live
primary and verified loaded; the Terraform bootstrap now carries the same rules.
The migration and rollout still need a fresh pushed commit and successful run.
Earlier runs 48689129688 and
48687624121 failed the IaC scan before the path-scoped AWS-0104 exception was
added.

## 10. Security checks — findings table

| Check | Tool / evidence | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | Gitleaks in run 48689700012 | Full history scan passed | High | Passed |
| Image scan | Trivy ARM64 image scan in run 48689700012 | Critical vulnerability scan passed | Medium | Passed |
| IaC scan | Trivy config scan in run 48689700012 | Passed with a path-scoped, expiring AWS-0104 exception for required NAT egress in `deploy/aws/terraform/main.tf` | Medium | Passed with documented exception |
| Password policy | App code/test and PostgreSQL hook source | Runtime DB rejection and role actions not tested | Medium | Partial |
| Network review | Terraform SG/NACL definitions and refreshed plan | NAT port 80 is still open in AWS; plan proposes removing it. EKS API allows `0.0.0.0/0` | High | Open |
| Storage review | Live S3 API checks | Bucket private and SSE-S3; NAT root EBS unencrypted; lifecycle still planned | High | Partial |
| IAM review | EKS app Terraform apply and Secrets Manager version metadata | App role policy now grants only the application secret and app-only DB secret; runtime and migration split secrets have AWSCURRENT versions. App rollout with these ARNs is still pending. | High | Partial |
| TLS | ALB listener and Ingress | HTTP only; no ACM certificate/domain | High for production; accepted for demo only if documented | Open |

## 11. Infrastructure as Code

The root Terraform stack in `deploy/aws/terraform` owns the VPC, subnets,
NAT, bucket, secrets metadata, and PostgreSQL resources. A separate stack in
`deploy/aws/eks-app` discovers the existing EKS cluster and manages its app
extension. Kubernetes manifests live in `deploy/kubernetes`. The stacks are
not yet organized as reusable Terraform modules.

Terraform state is local at `deploy/aws/terraform/terraform.tfstate` and is
ignored by Git, with a local backup file. It is not a remote/locked backend;
protect the machine and make a secure backup before future changes. The latest
normal-refresh root plan (11 Dec 2026, `enable_k3s=false`, `enable_alb=false`,
`enable_m3_postgres=true`) is **10 add, 4 change, 6 destroy, 0 replace**. It
adds the S3 endpoint, budget/notifications, lifecycle, snapshot policy/role,
and PostgreSQL dashboard/alarm. It changes PostgreSQL user data and volume
tags, DB IAM policy, and NAT SG ingress. It deletes only obsolete k3s IAM
profile/role/policies/attachment; the k3s server itself was already deleted
outside Terraform. No VPC, subnet, DB instance, S3 bucket, or database secret
is planned for destruction. Do not apply the whole plan until its DB user-data
and cleanup actions have been reviewed separately.

`terraform fmt -check -recursive`, root `terraform validate`, and EKS stack
`terraform validate` pass locally. The EKS extension stack was applied on 11 Dec
2026: 20 resources added, one app IAM policy updated, and zero resources
destroyed. This created the GitHub OIDC deploy role and EKS access entry, two
split-secret metadata resources, migration Pod Identity, CloudWatch observability,
four alarms, dashboard, SNS topic, and email subscription. The root Terraform
stack and its state were not applied or changed by this operation.

## 12. Monitoring and logging

Metrics Server is live and `metrics.k8s.io` is available; the last observed HPA
reading was `3%/60%`. Application JSON logging, request IDs, `/metrics`, a
ServiceMonitor, and ADOT injection are configured. The CloudWatch Observability
add-on, dashboard, and four EKS alarms (5xx >10/min, unhealthy targets, p95 >1
second, worker CPU >80%) have been created. The SNS email subscription is still
`PendingConfirmation`; confirm it from the AWS subscription email. No alarm has
been shown firing and resolving, and no saved request-ID query or trace screenshot
is attached. The root stack's PostgreSQL replication-lag dashboard/alarm remain
unapplied.

## 13. High availability, Well-Architected and cost

### Availability and drills

The app has two replicas across two AZs, the ALB has two healthy Pod targets,
and PostgreSQL has a primary/replica design across two AZs. The NAT instance,
EKS API endpoint configuration, and database failover procedure remain
availability/security risks. No zone-failure, DB restore, DB failover, HPA
load, pod deletion, or node failure drill has been completed and timed.

### Well-Architected review

- **Operational excellence:** Terraform, runbooks, CI workflow, and health endpoints exist. Attach a green run for the latest commit and drill logs.
- **Security:** private DB subnets, no SSH, IMDSv2, encrypted DB disks, Pod Identity, Secrets Manager, non-root Pods, and scoped S3 IAM are configured. Close NAT port 80, restrict the EKS public endpoint, encrypt NAT root storage, configure HTTPS, and attach scan results.
- **Reliability:** multi-AZ app replicas, ALB targets, PostgreSQL replica, WAL archiving, and HPA are configured. Measured recovery drills and stable readiness remain missing.
- **Performance efficiency:** Graviton/ARM64 workers, CPU requests/limits, HPA 60%, and Spot capacity reduce cost. Run a load test and verify S3/readiness latency after the gateway endpoint is applied.
- **Cost optimization:** one shared NAT, Spot workers, S3 lifecycle and short demo windows reduce cost. EKS is above the $15 cap when left on; shut down or remove billable demo resources after evidence collection.
- **Sustainability:** ARM64 nodes and short-lived resources reduce idle compute. Record runtime and teardown evidence.

### Cost

The personal cap is $15/month. AWS Cost Explorer returned `$0.00` month-to-date
for 1–10 December 2026 during this check; Cost Explorer can lag and this is not
a final bill. The live EKS standard-support control-plane price is $0.10/hour,
about $73 per 730-hour month before Auto Mode management, worker EC2, EBS,
public IPv4, ALB/LCU, NAT, database nodes, and traffic. This means a 24/7 EKS
architecture cannot fit the $15 cap. A current EKS standard-support cluster
fee is published on the [AWS EKS pricing page](https://aws.amazon.com/eks/pricing/).
The planned S3 Gateway Endpoint has no additional endpoint charge according
to [AWS VPC documentation](https://docs.aws.amazon.com/vpc/latest/privatelink/gateway-endpoints.html).

| Cost component | Estimate / evidence |
|---|---|
| EKS control plane | About $73/month at standard-support pricing; extra services/resources excluded |
| NAT + two DB EC2 + EBS | Additional hourly compute and persistent-volume charges; exact regional calculator estimate required |
| Two Spot workers + Auto Mode system node | Spot EC2 plus Auto Mode management fee; varies by capacity and time |
| ALB / public IPv4 / traffic | Additional hourly, LCU, address, and data-transfer charges |
| S3 | Storage, requests, lifecycle transition/retrieval, and transfer charges |
| Actual spend | Cost Explorer showed $0.00 for 1–10 Dec; attach final project-period export |

Three cost controls are implemented or documented: a single shared NAT instance,
Spot EKS workers, and short demo windows with teardown. S3 lifecycle and a
$15 budget alert are defined but pending root-stack Terraform apply. The EKS
extension stack now includes CloudWatch monitoring resources. Teardown has not
been performed because the live platform is needed for the defense.

## 14. Reflection

The hardest issue encountered so far was NAT bootstrap failure from memory
pressure on `t4g.nano`. The OOM log showed `dnf` being killed before NAT
forwarding was configured. The NAT was moved to `t4g.small`, and its bootstrap
was reduced to the required packages with a systemd service to restore
forwarding rules. A separate S3 readiness latency issue was then traced to a
synchronous bucket check on the NAT path; a scoped Gateway Endpoint and bounded
health-check client are now prepared in code.

For a future iteration, I would separate network, database, and application
state into independently reviewable stacks earlier, protect state with a
remote encrypted backend and locking, and schedule the expensive managed
cluster only for demonstration windows. The remaining operational evidence
must be collected before describing the platform as production-ready.

Tools used: Terraform, AWS CLI, kubectl, Docker/ECR, GitHub Actions, PostgreSQL,
Python, and the OpenAI Codex assistant for code review, implementation support,
and report drafting. I will verify the final wording and explain each design
decision and script during the defense.

## Evidence appendix — captured observations

Commands were read-only and run on 11 December 2026 unless stated otherwise.

```text
EKS: ci-akim-eks — ACTIVE — Kubernetes 1.37
EKS API endpoint: public; publicAccessCidrs = 0.0.0.0/0
Managed node group: ci-akim-shakirov-7864-app-spot
EKS app workers: m7g.medium in eu-central-1a; c7g.medium in eu-central-1b
Application Pods: 2/2 Running, one in each app AZ
HPA: CPU 3%/60%; min 2; max 4; replicas 2
PDB: minAvailable 1; allowed disruptions 1
metrics.k8s.io APIService: Available=True
ALB targets: 10.126.12.220:8000 healthy; 10.126.11.105:8000 healthy
/healthz: HTTP 200
/readyz: HTTP 200 in 10.58 seconds; db=true; storage=true
Recent Kubernetes events: readiness probe timeouts on both app Pods
S3 bucket: versioning Enabled; Block Public Access all true; SSE-S3 AES256
PostgreSQL EC2: primary 10.126.21.55 in AZ-a; replica 10.126.22.104 in AZ-b
NAT EC2: 10.126.1.92, t4g.small; root gp3 8 GiB unencrypted
Cost Explorer: USD 0.00 reported for 1–10 Dec 2026 (data may lag)
```

### Evidence still required before final PDF/submission

- Add screenshots/outputs for the network route/SG/NACL tables, SSM sessions, and DB port denial tests.
- Confirm the EKS system node no longer occupies a DB subnet, or justify its placement.
- Apply only a reviewed plan; verify the S3 endpoint removes S3 traffic from NAT and `/readyz` remains consistently fast.
- Record presigned attachment download and expiry, lifecycle JSON, snapshot dates, DB role denials, weak-password rejection, replication lag, and S3 WAL/backup listing.
- Run and time restore, failover, pod/node/zone failure, HPA/load, rollout, and rollback drills.
- Capture CloudWatch dashboards, four alarms, one firing/resolving notification, centralized logs, and request-ID trace/query.
- Run the current pushed CI workflow with secret/dependency/IaC/image scans and deployment; attach the actual run and immutable image digest.
- Restrict the EKS API CIDRs, correct NAT root EBS encryption through a separately reviewed replacement, configure HTTPS if a certificate/domain is available, confirm the budget email subscription, and attach final Cost Explorer output and teardown evidence.
