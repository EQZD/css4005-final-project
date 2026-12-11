# CSS4005 project architecture

```mermaid
flowchart TB
    Internet --> ALB[Internet-facing EKS Auto Mode ALB\n2 public AZs, HTTP currently]
    ALB --> Pods[Internship Offers Pods\n2+ replicas, spread over 2 AZs]
    subgraph EKS[Existing EKS cluster, eu-central-1]
        Pods --> Svc[Kubernetes Service]
        Pods --> SM[CloudWatch Observability add-on\nlogs, Container Insights, metrics, traces]
    end
    Pods -->|PostgreSQL 5432 over private network| PG1[PostgreSQL Primary\nDB subnet AZ-a]
    PG1 -->|asynchronous streaming WAL| PG2[PostgreSQL Standby\nDB subnet AZ-b]
    PG1 -->|WAL + hourly base/logical backups| S3EP
    PG2 -. promotion after operator fences primary .-> PG2
    Pods -->|items/* IAM-scoped access| S3EP
    S3EP[Planned S3 Gateway Endpoint
    app + db route tables; bucket/prefix policy] --> S3[(Existing private S3 bucket)]
    PG1 -->|Secrets Manager via EC2 role| SMDB[(Database bootstrap secret)]
    Pods -->|Pod Identity| SMAPP[(App runtime secret)]
    EKS -->|Spot EC2 workers in app subnets| Nodes[2 ARM64 workers, two AZs]
    Nodes -->|private egress| NAT[NAT EC2 instance]
    NAT --> Internet
    Admin[Operator] -->|AWS Systems Manager\nno SSH/bastion| PG1
    Admin -->|SSM| PG2
```

The diagram shows intended relationships; it is not proof that a particular
resource is currently healthy. The S3 Gateway Endpoint is prepared in Terraform
but has not been applied; app and DB S3 calls currently use the NAT route. The
EKS cluster and its Auto Mode system capacity pre-existed the project Terraform
stack. The app ALB is currently HTTP-only. PostgreSQL failover is manual and
the database endpoint must be updated after promotion.

## AWS Well-Architected pillars mapping

| Pillar | Project design/evidence | Remaining evidence to attach |
|---|---|---|
| Operational excellence | Terraform, deployment scripts, SSM runbooks, CI deployment and rollback workflow | Successful pipeline run; restore/failover drill records |
| Security | Private DB subnets, no SSH, IMDSv2, encrypted EBS, scoped IAM, Secrets Manager, non-root pods, image/IaC/secret scans | CI scan results, TLS certificate and restricted EKS endpoint |
| Reliability | Multi-AZ app replicas and DB standby, readiness checks, ALB targets, HPA, backups | Recorded zone/node failure, restore and timed RTO/RPO results |
| Performance efficiency | ARM64 Spot workers, requests/limits, CPU HPA 60%, CloudWatch metrics | Load-test output and observed scale-out/scale-in |
| Cost optimization | $15 budget alert, Spot compute, short demo window, teardown checklist | Actual Cost Explorer bill and teardown evidence |
| Sustainability | ARM64 Graviton, short-lived demo resources, object lifecycle/backup retention | Record actual runtime and deleted demo resources |

## Current service flow

The active EKS Ingress sends HTTP to the app Service using Pod IP targets and
checks `/readyz`. The pod annotation enables ADOT Python auto-instrumentation
for CloudWatch Application Signals. The application connects to PostgreSQL
Primary using the `app_rw` login and writes attachments to the `items/` S3 prefix
using Pod Identity. It exposes `/metrics`; the CloudWatch Observability add-on
does not install the Prometheus Operator ServiceMonitor CRD, so that endpoint
is not claimed as scraped until a compatible collector configuration is added. The
separate schema migration Job uses a migration-only secret. The PostgreSQL standby
streams asynchronously and is promoted manually after fencing the former
primary.
