# ADR-004: Managed EKS, immutable delivery and CloudWatch observability

**Status:** Accepted for the coursework implementation; AWS extension changes
are prepared in Terraform and still require a reviewed apply.

## Context

The personal variant calls for managed Kubernetes if credits are available.
The account's eight On-Demand Standard vCPU quota was insufficient for the
proposed combination of a NAT instance, two database nodes and three 2-vCPU
k3s nodes. The existing `ci-akim-eks` cluster uses EKS Auto Mode and runs the
application on two ARM64 Spot workers in separate AZs. The app needs secure
image delivery, namespace-scoped deployment access, central logs/metrics and a
rollback path.

## Decision

Keep the existing EKS cluster outside this repository's Terraform ownership;
the `eks-app` stack discovers it and manages only the project extension. Use an
immutable ARM64 ECR image, GitHub Actions OIDC, Terraform-scoped ECR push and
namespace deployment access, a one-shot migration Job with a separate IAM
identity, and a manual `kubectl rollout undo` workflow. Install the CloudWatch
Observability EKS add-on and create a Prometheus `ServiceMonitor` for the app.
No long-lived AWS credentials are stored in GitHub.

## Alternatives

- Self-hosted k3s would avoid the EKS control-plane cost but fail the selected
  managed-Kubernetes variant and compete for the limited EC2 quota.
- Static AWS keys in GitHub secrets would be simpler to start but long-lived
  and harder to scope than OIDC sessions.
- AWS Load Balancer Controller was not added: the existing cluster uses EKS
  Auto Mode ingress, which already registers Pod IP targets and avoids an
  additional controller deployment and IAM role.

## Consequences and limitations

The Terraform stack does not own the cluster itself. It must be applied before
the GitHub role, add-on, ECR repository and Pod Identity resources exist. The
workflow also requires repository variables documented in `docs/eks-demo.md`.
The current ALB is HTTP-only, the EKS API endpoint was observed open to all
IPv4 addresses, and Spot interruptions can reduce worker capacity. The EKS
control plane alone exceeds the $15/month project budget when left on for a
full month. GitHub deploy and rollback runs, the rollback failure drill, and
central telemetry must be recorded as evidence after configuration is applied.

## Validation

Static workflow and Terraform checks are local preflight only. The actual OIDC
assumption, image push/scan, deployment, rollback, log forwarding, metrics and
alert delivery require AWS/GitHub execution and are not claimed as complete.
