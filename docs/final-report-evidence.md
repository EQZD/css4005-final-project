# Final report evidence checklist

Use this checklist while completing the supplied report template. Do not claim
success for an operation without attaching its output or screenshot.

| Report section | Repository material | Evidence still to attach |
|---|---|---|
| Problem, variant, architecture | `personalvariant.txt`, `docs/architecture.md` | Final diagram export and presenter/student details |
| Design decisions | `docs/adr/ADR-001*` through `ADR-004*` | Link each ADR from the report |
| Network and bastion-less access | `deploy/aws/terraform`, M2 README section | VPC/subnet route evidence; Session Manager session evidence |
| Containers and security | `Dockerfile`, `.github/workflows/ci.yml` | Actual ARM64 build and Trivy/Gitleaks/pip-audit results |
| Managed Kubernetes | `deploy/aws/eks-app`, `deploy/kubernetes`, `docs/eks-demo.md` | Node AZs, two ready replicas, ALB healthy targets, HPA metrics |
| Database and R7 | `docs/m3-postgres.md`, M3 scripts | Role/password checks; replication lag; successful restore and timed failover |
| Storage and recovery | S3 lifecycle/IAM, M3 backup scripts | Presigned download test; S3 backup listing; restore output |
| Monitoring, logging and tracing | EKS CloudWatch add-on, ServiceMonitor, ADOT injection, Terraform dashboards/alarms | Dashboard screenshot, log events, Application Signals traces, alarm notification test |
| CI/CD | `.github/workflows/ci.yml` | Green workflow run, immutable ECR digest, rollback run |
| Cost and sustainability | Terraform budget, `docs/architecture.md` | Actual Cost Explorer amount, budget notification, teardown evidence |

## Known incomplete demonstrations

- The current ALB has no HTTPS listener because no issued ACM certificate and
  owned domain were provided.
- Restore, RPO, RTO, failover, pod/node/AZ failure, HPA load test, CI rollback,
  and budget notification must be executed and timed. They are not inferred
  from code or a healthy status snapshot.
- The EKS public API endpoint should be restricted to the presenter's current
  IP after access is confirmed.
- The final coursework PDF must be completed from the provided report template
  and include the actual evidence listed above.
