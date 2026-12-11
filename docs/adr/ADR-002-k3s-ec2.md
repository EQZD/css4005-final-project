# ADR-002: k3s on EC2 instead of EKS

## Status

Accepted, with documented availability limits.

## Decision

Use k3s on ARM64 EC2 in the private application subnets: one k3s server in
`eu-central-1a`, plus one worker in each application AZ. The Deployment has
two replicas and a hard zone spread constraint. Thus a lost worker has a
remaining worker in the other AZ; the server is also schedulable if additional
capacity is required. Traefik is k3s's built-in ingress. PostgreSQL is not a
Kubernetes workload and remains in the private DB subnets.

This is deliberately **not** a highly available control plane. Embedded-etcd
HA needs an odd quorum of at least three k3s server nodes. Three server-class
instances, EBS and public IPv4/NAT costs cannot credibly remain below the
$15/month cap, and EKS's per-cluster charge makes the budget still less
realistic. A single k3s server means a server/AZ failure leaves existing pods
running but prevents Kubernetes API, scheduling, HPA reconciliation and rapid
recovery until the server is restored.

## Security and ALB

The bootstrap token is an existing SSM SecureString generated outside
Terraform. Terraform stores only its name, not value; user data retrieves it
at boot through the node role's `ssm:GetParameter`. App credentials are created
with `kubectl create secret`, never in tfvars, state or Git.

For optional ALB mode, AWS Load Balancer Controller's `TargetGroupBinding`
selects the Traefik Service and makes real RegisterTargets/DeregisterTargets
calls as Traefik pods change. Static IP registration would become stale after
rescheduling. The target group is not working until AWS reports healthy targets.
