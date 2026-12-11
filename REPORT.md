# CSS4005 Final Project Report — Internship Offers

**Evidence snapshot - 11 December 2026.** This report separates live evidence, code configuration, and unperformed acceptance drills. The appendix embeds captured CLI/API output images; raw command outputs are preserved in `evidence/final-report/cli/`. Pending items are not represented as completed.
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
| monthly_budget_usd | $15 | Live AWS Budget is $15; 50%, 80%, and 100% threshold notifications are configured. Email subscribers exist, but SNS remains PendingConfirmation until the AWS email link is clicked |
| db_engine | PostgreSQL | PostgreSQL 15 bootstrap templates and live primary/replica EC2 instances |
| clickhouse_required | no | No ClickHouse node or `CLICKHOUSE_URL` is configured |
| cluster | managed-k8s-if-credits | Existing EKS cluster `ci-akim-eks`, status `ACTIVE`; extension stack in `deploy/aws/eks-app` |
| hpa_cpu_target | 60% | Live HPA reports `2%/60%`, two replicas |
| password_min_length | 15 | Application checker, DB password hook template, and CI test code |
| password_require_symbol | no | Application policy and variant test |
| alert_cpu_pct | 80% | 80% CPU alarm threshold is required, but the two stale worker alarms were removed; no CPU alarm currently covers the replacement workers |
| alert_5xx_per_min | 10 | ALB 5xx alarm exists at 10/min; the active ALB alarm is currently `OK`; notification path remains unconfirmed |
| backup_retention_days | 14 | PostgreSQL backup retention is configured in scripts; S3 lifecycle and DLM snapshot policy are not active/verified |

## 2. Architecture

### 2.1 Diagram

```mermaid
flowchart LR
    User[Internet user] -->|HTTP 80; HTTPS not configured| ALB[Internet-facing ALB\nEKS Auto Mode]
    ALB -->|IP targets :8000; /readyz| SVC[Kubernetes Service]
    SVC --> APP[Internship Offers\n2 ARM64 Pods in two AZs]
    subgraph VPC[10.126.0.0/16 — eu-central-1]
      subgraph AZA[eu-central-1a]
        APPA[App subnet 10.126.11.0/24\nSpot worker c6g.medium]
        DB1[DB subnet 10.126.21.0/24\nPostgreSQL primary t4g.small]
      end
      subgraph AZB[eu-central-1b]
        APPB[App subnet 10.126.12.0/24\nSpot worker c6g.medium]
        DB2[DB subnet 10.126.22.0/24\nPostgreSQL replica t4g.small]
        SYS[EKS Auto Mode system node\ncurrently observed in DB subnet]
      end
      DB1 -->|async WAL streaming| DB2
      APP -->|DB 5432| DB1
      APP -->|S3 calls through current NAT route| NAT
      DB1 -->|WAL and backups through current NAT route| NAT
      NAT --> S3[(Existing private bucket)]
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

The S3 Gateway Endpoint is not attached. Live app and DB route tables send default traffic through the shared NAT instance, so S3 requests currently use NAT egress. The NAT instance remains a shared egress point and single point of failure. The Auto Mode system node remains in DB subnet B because EKS-managed NodeClass default explicitly includes all four app and DB subnets. This is an unintended placement finding; see docs/operations/eks-api-and-system-node.md.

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
| App | `eu-central-1a` | `10.126.11.0/24` | Default route through NAT; S3 Gateway Endpoint absent |
| App | `eu-central-1b` | `10.126.12.0/24` | Default route through NAT; S3 Gateway Endpoint absent |
| DB | `eu-central-1a` | `10.126.21.0/24` | Default route through NAT; S3 Gateway Endpoint absent |
| DB | `eu-central-1b` | `10.126.22.0/24` | Default route through NAT; S3 Gateway Endpoint absent |

| Rule | Source / destination | Port | Purpose / status |
|---|---|---:|---|
| Public ALB ingress | Internet | TCP 80 | Active application entry point; HTTP only |
| Public ALB ingress | Internet | TCP 443 | No listener/certificate is configured |
| App target ingress | ALB / cluster security path | TCP 8000 | Application Pod target port |
| PostgreSQL ingress | App security group | TCP 5432 | App-to-database connections |
| PostgreSQL replication | DB security group itself | TCP 5432 | Primary/replica streaming |
| SSH | Internet | TCP 22 | No SSH rule; administration is intended through SSM |
| NAT HTTP ingress | Internet | TCP 80 | Closed on 11 Dec 2026 by targeted Terraform update; ALB is the active app entry point |

Live AWS confirms the custom DB NACL is attached to both DB subnets and has PostgreSQL, ephemeral return, HTTPS egress, and deny-all remainder rules. DB SG allows TCP/5432 only from app and DB SGs. A workstation probe to the NAT public IP on TCP/5432 returned `False`; DB instances have no public IP. The separate probe from a public-tier host remains unrun. EKS public API was restricted on 11 Dec 2026 to 178.88.24.205/32. AWS CLI credentials provide a recovery path to update the CIDR if the client IP changes. NAT TCP/80 was removed; private forwarding rules remain.

## 4. Compute, Linux and the Kubernetes cluster

### Live compute snapshot

| Role | Type / architecture | AZ | Placement / current observation |
|---|---|---|---|
| NAT | `t4g.small`, ARM64 | `eu-central-1a` | `10.126.1.92`; root gp3 8 GiB is **unencrypted** |
| PostgreSQL primary | `t4g.small`, ARM64 | `eu-central-1a` | `10.126.21.55`; encrypted 16 GiB root and 30 GiB data EBS |
| PostgreSQL replica | `t4g.small`, ARM64 | `eu-central-1b` | `10.126.22.104`; encrypted 16 GiB root and 30 GiB data EBS |
| EKS managed Spot worker | `c6g.medium`, ARM64 | `eu-central-1a` | `10.126.11.163`; app subnet (live node IP) |
| EKS managed Spot worker | `c6g.medium`, ARM64 | `eu-central-1b` | `10.126.12.132`; app subnet (live EC2 observation) |
| EKS Auto Mode system capacity | ARM64 Bottlerocket node | `eu-central-1b` | `10.126.22.69`; observed in DB subnet, running system components; exact EC2 type not confirmed in this capture |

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
currently `2%/60%` with `2` replicas, min `2`, max `4`.

The deployed image 81cd89033d090b0024b4ad2845cb6e64b8e212ca includes bounded/cached S3 health checks. A five-request sample at 08:47 +05 on 11 Dec returned 2 HTTP 200 and 3 HTTP 503 responses (0.21-10.23 seconds). A later corrected PowerShell run at about 09:00 returned 5/5 HTTP 200 in 0.18-0.28 seconds. The later sample is encouraging but does not prove sustained readiness; the S3 Gateway Endpoint remains unapplied.

The Dockerfile builds a Python 3.12 slim runtime, installs dependencies in a
build stage, runs as UID 10001, and has a `/healthz` container health check.
The live ARM64 image uses immutable tag `81cd89033d090b0024b4ad2845cb6e64b8e212ca`; running container digest is `sha256:b71cac488822aa1a4c1033446861913353ac821498208e7a90d891bad9cff7d0`.

| Evidence item | Status |
|---|---|
| `kubectl get nodes` and pod AZ spread | Captured: two application Pods on workers in `eu-central-1a` and `eu-central-1b`; system node in DB subnet B |
| Two ready app replicas | Current snapshot: 2/2 Ready, one Pod in each app AZ |
| Rolling update | CI run 48699311473 completed deployment rollout successfully; zero failed client requests were not measured |
| Rollback | Not demonstrated; workflow rollback job was skipped |
| Pod deletion/self-heal | Completed 11 Dec: deleted one Pod; 10 concurrent ALB `/healthz` calls returned HTTP 200; Deployment recovered to 2/2 Ready in 76 seconds. Raw output: `evidence/final-report/cli/24_pod_self_healing_drill.txt` |
| Worker-node failure / zone failure | Not run; do not terminate a node before a recovery plan and remaining capacity are confirmed |
| `systemctl`, `ss -tulpn`, SSM session evidence | Attach from NAT and DB instances; not captured in this report |

## 5. Load balancing and auto scaling

The internet-facing ALB spans both public subnets, listens on HTTP 80, and checks /readyz against IP targets on port 8000. Latest target-health query showed both current Pod IPs healthy. The 08:47 sample returned two 200 and three 503 responses; a later 09:00 sample returned five 200 responses. Readiness still needs a longer sustained sample. HTTPS is not configured.

Pod scaling is configured by the HPA at CPU 60%, with 2–4 replicas. Node capacity
is a fixed two-node Spot group, so node scaling requires a documented manual
capacity change. No load test, scale-out/scale-in graph, zero-error rolling
update, self-healing test, or node/zone failure drill has been recorded.
HTTPS is not configured because there is no owned domain and issued ACM
certificate attached to this ALB.

## 6. Storage

The existing private bucket is
`ci-akim-shakirov-7864-uploads-20261210134637422100000003`. Live AWS reads on 11 December confirm versioning `Enabled`, all four S3 Block Public Access settings `true`, and SSE-S3 (`AES256`) default encryption. `GetBucketLifecycleConfiguration` returned `NoSuchLifecycleConfiguration`; lifecycle is absent. A real presigned upload/download/expiry test remains unrecorded.

Application code stores attachments in S3 and returns short-lived presigned downloads. Real upload/download/expiry is not yet tested. PostgreSQL data is on a separate encrypted 30 GiB gp3 EBS volume. DLM snapshot policy is not active. The two 20 GiB volumes created on 11 Dec are root disks attached to the two current EKS workers; they are not orphaned and must not be deleted. NAT root volume `vol-0ad7b2244a829b25c` is unencrypted. Terraform now requests an encrypted 8 GiB gp3 root volume, which requires a reviewed NAT replacement; it has not been applied.


## 7. Self-hosted database

PostgreSQL 15 is configured with a primary in `eu-central-1a` and a streaming
replica in `eu-central-1b`. The replica bootstrap waits for the primary address
and uses `pg_basebackup`; the primary configures `wal_level=replica`, WAL
archiving to `s3://<bucket>/postgres/wal/`, and a 60-second archive timeout.
Hourly physical and logical backup scripts are configured under `postgres/`; the retention code removes current and noncurrent S3 object versions after 14 days. Live S3 listing confirms physical base-backup and WAL objects through 11 Dec 04:36 UTC, but `postgres/logical/` is empty. A logical restore cannot yet be run. A DLM policy is present in Terraform but not deployed; no automatic DLM snapshots are being produced.

The roles are:

| Role | Intended permissions | Required negative evidence |
|---|---|---|
| `admin` | Schema owner/migration actions; not used by the app runtime | Show app role cannot assume/use admin privileges |
| `app_rw` | Application DML. The target code disables runtime schema creation and runs migrations in a one-shot Job with a separate migration identity. | Show denied administrative actions; confirm the deployed image has the migration path |
| `app_ro` | Read-only report access | Show INSERT/UPDATE/DELETE denied |
| `replicator` | PostgreSQL replication protocol only | Show ordinary table writes denied |

The latest public GitHub Actions run (#8, `48699311473`) shows the schema-migration step completed successfully; no Job currently exists because the workflow deletes the prior Job before creating a new one. The active runtime uses a separate migration identity;
the application does not receive the database admin secret. Password checking
is configured for at least 15 characters, with no symbol requirement. The
database hook is built from `passwordcheck.c`. **Live role/grant checks, weak password rejection in PostgreSQL, replication lag, and archive continuity have not been recorded.** S3 currently contains physical base-backup and WAL objects, but the `postgres/logical/` prefix is empty; a logical restore cannot yet be run.

The live ConfigMap in namespace internship-offers has AUTO_CREATE_SCHEMA=false and APP_OWNER=Akim Shakirov (S23070455). CI run 48699311473 completed schema migration and deployed the app. The live Deployment uses distinct application and database runtime Secrets, loaded by an init container through EKS Pod Identity; secret values were not queried. The migration Job has since been removed. Live role/grant tests and PostgreSQL weak-password rejection remain pending.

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

EC2 uses instance profiles/SSM and the Kubernetes workload uses EKS Pod Identity. The app-only and migration-only Secrets Manager secrets have been deployed. The live app Deployment starts a secret-loader init container, and its current Pods are Ready; the runtime app does not receive the full database admin secret. Secret values were not printed or queried during evidence capture. A credential rotation drill remains pending.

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
The live Deployment uses immutable tag `81cd89033d090b0024b4ad2845cb6e64b8e212ca`; the running image digest is `sha256:b71cac488822aa1a4c1033446861913353ac821498208e7a90d891bad9cff7d0`. The workflow runs lint/tests, dependency and full-history secret scans, Terraform/IaC/image scans, ARM64 build/push, migration, Kubernetes deployment, and rollout wait using GitHub OIDC.

The latest full workflow, [run 48699311473](https://github.com/EQZD/css4005-final-project/actions/runs/48699311473), completed with `success` on commit `81cd89033d090b0024b4ad2845cb6e64b8e212ca`. The quality/secrets, ARM64 build/image scan, and publish/deploy jobs all succeeded. The deploy step completed the schema migration and rollout. The rollback job was skipped; no rollback drill is claimed. Earlier failures were fixed: the GitHub OIDC role received repo-scoped `ecr:BatchGetImage`, and PostgreSQL `pg_hba.conf` now allows the migration role from the app subnets. The Terraform bootstrap template includes these HBA rules.

## 10. Security checks — findings table

| Check | Tool / evidence | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | Gitleaks in run 48699311473 | Full history scan passed | High | Passed |
| Image scan | Trivy ARM64 image scan in run 48699311473 | Critical vulnerability scan passed | Medium | Passed |
| IaC scan | Trivy config scan in run 48699311473 | Passed with a path-scoped, expiring AWS-0104 exception for required NAT egress in `deploy/aws/terraform/main.tf` | Medium | Passed with documented exception |
| Password policy | App code/test and PostgreSQL hook source | Runtime DB rejection and role actions not tested | Medium | Partial |
| Network review | Live SG/NACL APIs and Terraform targeted apply | NAT TCP/80 closed; EKS public API restricted to 178.88.24.205/32 | High | Network restrictions updated; DB reachability tests pending |
| Storage review | S3/EBS Describe APIs | BPA and SSE-S3 enabled; lifecycle absent; NAT root EBS unencrypted | High | Open / partial |
| IAM review | EKS extension and live Pod spec | App and migration use separate Pod Identity roles and Secrets Manager ARNs; current app Pods are Ready. Rotation and policy-denial tests remain pending. | High | Partial |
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
The EKS extension stack was applied on 11 Dec 2026: 20 resources added, one app IAM policy updated, zero destroyed. It created GitHub OIDC, EKS access entry, split-secret resources, migration Pod Identity, CloudWatch observability, alarms, dashboard, SNS topic and subscription. The $15 monthly Budget and 50/80/100% thresholds are live; SNS email remains PendingConfirmation. A later targeted root Terraform apply changed only NAT SG to remove public TCP/80 (0 add, 1 change, 0 destroy). EKS API CIDR was restricted by AWS CLI to current client /32; this setting is not managed by root Terraform.

## 12. Monitoring and logging

Metrics Server is live and metrics.k8s.io is available; latest HPA was 2%/60%. Three ALB alarms are currently OK. Two obsolete CPU alarms tied to replaced workers were removed. SNS email remains PendingConfirmation. The application dashboard exists, but its CPU widget still references the old worker IDs. A request-ID query definition exists but its literal filter needs correction; the application log group currently reports 0 stored bytes. No replication-lag dashboard/alarm is deployed.

## 13. High availability, Well-Architected and cost

### Availability and drills

Latest live snapshot has two app replicas across two AZs and two healthy ALB targets. A Pod self-healing drill completed: one Pod was deleted, ten ALB `/healthz` checks remained HTTP 200, and the Deployment returned to 2/2 Ready in 76 seconds. DB restore/failover, HPA load, node drain, and zone-failure drills remain unrun. NAT remains a single point of failure; EKS public API is restricted to current client /32 and needs updating if that address changes.

### Well-Architected review

- **Operational excellence:** Terraform, runbooks, CI workflow, and health endpoints exist. CI run 48699311473 is green; required drill logs are still missing.
- **Security:** private DB subnets, no SSH, IMDSv2, encrypted DB data disks, Pod Identity, Secrets Manager, non-root Pods, and scoped S3 IAM are configured. NAT public TCP/80 is closed and EKS API CIDR is restricted. NAT root EBS remains unencrypted; HTTPS and more evidence remain outstanding.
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

Three cost controls are implemented or documented: shared NAT, Spot EKS workers, and short demo windows. The $15 Budget and threshold notifications are live; SNS email confirmation is pending. S3 lifecycle is absent. CloudWatch resources exist; alarm firing/resolution has not been demonstrated. The existing dashboard needs its CPU widget updated to current workers before screenshot. Teardown has not been performed.
The $15 Budget and thresholds are live; SNS confirmation remains pending. The EKS extension stack includes CloudWatch resources. Teardown has not been performed because the live platform is needed for the defense.

## 14. Reflection

The hardest issue encountered so far was NAT bootstrap failure from memory
pressure on `t4g.nano`. The OOM log showed `dnf` being killed before NAT
forwarding was configured. The NAT was moved to `t4g.small`, and its bootstrap
was reduced to the required packages with a systemd service to restore
The bounded/cached S3 check is in the live image, but the latest sample returned 3 of 5 readiness checks as 503; stable readiness has not been demonstrated.

For a future iteration, I would separate network, database, and application
state into independently reviewable stacks earlier, protect state with a
remote encrypted backend and locking, and schedule the expensive managed
cluster only for demonstration windows. The remaining operational evidence
must be collected before describing the platform as production-ready.

Tools used: Terraform, AWS CLI, kubectl, Docker/ECR, GitHub Actions, PostgreSQL,
Python, and the OpenAI Codex assistant for code review, implementation support,
and report drafting. I will verify the final wording and explain each design
decision and script during the defense.

## Evidence appendix - live CLI/API output and architecture diagram

The cli directory preserves raw command/API text outputs. Thirty genuine user-captured terminal, AWS Console, and GitHub screenshots are included; generated terminal cards are not presented as screen captures. Two stale alarm screenshots and two failed/noisy IAM command captures were omitted.

### Architecture diagram

![Current AWS architecture; system capacity node remains in DB subnet](evidence/final-report/architecture-diagram.png)

This illustration reflects the current observation: two app Pods on app-subnet workers, the EKS Auto Mode system node in DB subnet B, PostgreSQL primary/replica, shared NAT, and public ALB. It is an architecture diagram, not a screenshot.

\n\n\n\n### Captured screenshots

![Screenshot 2: corrected PowerShell readiness sample; the first attempt had a syntax error, the corrected run returned 5/5 HTTP 200](evidence/final-report/screenshots/Screenshot_2.png)

![Screenshot 3: EKS endpoint restricted to the current operator /32; cluster subnet IDs are visible](evidence/final-report/screenshots/Screenshot_3.png)

![Screenshot 4: ALB target group health output; the raw CLI capture lists both targets](evidence/final-report/screenshots/Screenshot_4.png)

![Screenshot 5: S3 versioning, public access block, encryption, CloudWatch alarms, and the $15 Budget](evidence/final-report/screenshots/Screenshot_5.png)

![Screenshot 6: successful GitHub Actions run 8; rollback job was skipped](evidence/final-report/screenshots/Screenshot_6.png)

![Screenshot 7: EKS console workload status overview](evidence/final-report/screenshots/Screenshot_7.png)

![Screenshot 8: EKS cluster active on Kubernetes 1.37 with three nodes](evidence/final-report/screenshots/Screenshot_8.png)

![Screenshot 9: EC2 instance list; one older worker is terminated and current NAT, database, and app nodes are listed](evidence/final-report/screenshots/Screenshot_9.png)

![Screenshot 10: EBS volume and snapshot list; the console shows no default DLM policy](evidence/final-report/screenshots/Screenshot_10.png)

![Screenshot 11: AWS Security Groups list; detailed rule output remains in CLI evidence](evidence/final-report/screenshots/Screenshot_11.png)

![Screenshot 12: active internet-facing ALB spanning two Availability Zones](evidence/final-report/screenshots/Screenshot_12.png)

### Additional captured screenshots (Figures B12-B30)

![Figure B12. Screenshot 1: VPC route-table inventory. The account view also includes a default VPC route table; only rows labelled for the CSS4005 project belong to this design.](evidence/final-report/screenshots/Screenshot_1.png)

![Figure B13. Screenshot 13: DB route table: both DB subnets use the NAT network interface for the default route; the route is Active.](evidence/final-report/screenshots/Screenshot_13.png)

![Figure B14. Screenshot 14: DB route table subnet associations: DB subnet A (10.126.21.0/24) and DB subnet B (10.126.22.0/24).](evidence/final-report/screenshots/Screenshot_14.png)

![Figure B15. Screenshot 15: App route table: the default route uses the NAT network interface and is Active.](evidence/final-report/screenshots/Screenshot_15.png)

![Figure B16. Screenshot 16: App route table subnet associations: app subnet A (10.126.11.0/24) and app subnet B (10.126.12.0/24).](evidence/final-report/screenshots/Screenshot_16.png)

![Figure B17. Screenshot 17: Public route table: default route to the Internet Gateway is Active.](evidence/final-report/screenshots/Screenshot_17.png)

![Figure B18. Screenshot 18: Public route table subnet associations: public subnet A (10.126.1.0/24) and public subnet B (10.126.2.0/24).](evidence/final-report/screenshots/Screenshot_18.png)

![Figure B19. Screenshot 21: Application Security Group inbound rules: TCP/32080 from the NAT Security Group and self-referencing traffic.](evidence/final-report/screenshots/Screenshot_21.png)

![Figure B20. Screenshot 22: Application Security Group outbound rules shown in the AWS console.](evidence/final-report/screenshots/Screenshot_22.png)

![Figure B21. Screenshot 23: Database Security Group outbound rules shown in the AWS console; this image is not evidence of inbound rules.](evidence/final-report/screenshots/Screenshot_23.png)

![Figure B22. Screenshot 24: Database Security Group inbound rules: TCP/5432 is allowed from the application Security Group and the DB Security Group.](evidence/final-report/screenshots/Screenshot_24.png)

![Figure B23. Screenshot 25: Live Deployment Pod specification uses separate app and database secret ARNs; the init container writes selected keys to in-memory files. No credential values are displayed.](evidence/final-report/screenshots/Screenshot_25.png)

![Figure B24. Screenshot 28: Workstation TCP/5432 probe to the NAT public IP returned TcpTestSucceeded=False. The lower Pod probe used a placeholder hostname and failed DNS resolution, so it is not a valid test.](evidence/final-report/screenshots/Screenshot_28.png)

![Figure B25. Screenshot 29: SSM session from the public-tier NAT host to the DB primary on TCP/5432 returned closed. This is the public-tier-to-private-DB denial check.](evidence/final-report/screenshots/Screenshot_29.png)

![Figure B26. Screenshot 30: PostgreSQL primary archive status after a marker insert and WAL switch: archived WAL count and last archive time are visible. This does not prove replica replay, restore success, or an RPO bound.](evidence/final-report/screenshots/Screenshot_30.png)

![Figure B27. Screenshot 31: AWS SNS subscription confirmation email was received. The email alone does not prove that the subscription link was confirmed; AWS still reported PendingConfirmation at the last status check.](evidence/final-report/screenshots/Screenshot_31.png)

![Figure B28. Screenshot 32: CloudWatch alarm list at capture time: three ALB alarms were in OK state. No alarm transition is shown.](evidence/final-report/screenshots/Screenshot_32.png)

![Figure B29. Screenshot 33: CloudWatch dashboard with ALB metrics. The CPU widget still refers to previous worker instance IDs, so those CPU series are historical and not current worker evidence.](evidence/final-report/screenshots/Screenshot_33.png)

![Figure B30. Screenshot 34: CloudWatch Logs Insights request-ID query editor. The filter still contains PASTE_REQUEST_ID and has not been run; this is an incomplete query definition, not query-result evidence.](evidence/final-report/screenshots/Screenshot_34.png)

### Latest live observations

- Application namespace: internship-offers; Deployment 2/2, Pods in AZ-a and AZ-b.
- HPA CPU 2%/60%, min 2, max 4; PDB minAvailable 1; metrics API available.
- APP_OWNER is Akim Shakirov (S23070455); AUTO_CREATE_SCHEMA=false. The app init container reads separate runtime Secrets; no secret value was queried.
- Both ALB Pod targets were healthy. The 08:47 /readyz sample returned 2 HTTP 200 and 3 HTTP 503 (cli/23_readyz_current.txt); a later PowerShell capture at about 09:00 returned 5/5 HTTP 200.
- NAT public TCP/80 is closed. EKS public API CIDR is 178.88.24.205/32; update it if the operator public IP changes.
- The $15 Budget and thresholds are configured. SNS email remains PendingConfirmation until the owner clicks AWS confirmation.
- NAT root EBS remains unencrypted; remediation requires a reviewed NAT replacement.

### Screenshot evidence

Captured in Figures B12-B30: route tables and subnet associations; app/DB SG rules; split-secret Pod specification; workstation and public-tier TCP/5432 denial checks; PostgreSQL WAL archive status; SNS confirmation email; CloudWatch dashboard and alarm list; request-ID query editor. Still needed: DB NACL screenshot, NAT/DB `systemctl` and `ss -tulpn`, confirmed SNS subscription, alarm transition, current-worker CPU dashboard, runnable request-ID query, lifecycle/DLM evidence, and DB role/replication/restore/failover drills. Screenshots 19-20 (old CPU alarms) and 26-27 (failed/noisy IAM command attempts) are not included as evidence. Raw command output is in cli/.

## Evidence still required before submission

- **Networking/compute:** SSM session, `systemctl` and `ss -tulpn` from NAT and DB; public-tier TCP/5432 denial test. Workstation probe to NAT public IP on 5432 returned False; DB nodes have no public IP. Route tables and app/DB SG details are now shown in Figures B12-B25. DB NACL screenshot and NAT/DB `systemctl`/`ss -tulpn` output are still needed.
- **Security:** private DB subnets, no SSH, IMDSv2, encrypted DB data disks, Pod Identity, Secrets Manager, non-root Pods, and scoped S3 IAM are configured. NAT public TCP/80 is closed and EKS API CIDR is restricted. NAT root EBS remains unencrypted; HTTPS and more evidence remain outstanding.
- **Storage:** active lifecycle policy/JSON, presigned upload/download/expiry, DLM snapshot dates/list, final Cost Explorer export.
- **Database R7:** live role/grant denials, PostgreSQL weak-password rejection, replication lag, WAL/backup object listing, restore test and timed failover. RPO 15 min/RTO 30 min are targets, not measured results.
- **Kubernetes/HA:** rollback, node/zone failure, load test and HPA scale-out/scale-in graphs. Pod kill/self-healing completed: 10/10 health requests returned 200; recovery to 2/2 took 76 seconds. Latest deploy succeeded; rollback job skipped.
- **Identity/monitoring:** secret rotation, SNS confirmation remains pending despite receipt of the email; alarm firing/resolving proof, execution of the request-ID query, update of the dashboard CPU widget to current workers, and database replication-lag dashboard/alarm remain outstanding. Current application Logs group has 0 stored bytes.
- **IaC/cost/submission:** root plan not applied; no destroy/apply rebuild timing, remote state lock, 24/7 Pricing Calculator estimate, final spend, budget email confirmation, teardown proof, or demo video.
