# ADR-001: Cost-optimized ingress with an on-demand ALB demonstration mode

## Status

Accepted.

## Context

The project budget is capped at $15/month. A public Application Load Balancer is useful for R5, but it has an hourly charge while it exists, plus LCU charges. Keeping it permanently would consume a disproportionate part of the budget before compute, public IPv4, EBS, and data-transfer charges are considered.

## Decision

Terraform defaults to `enable_alb = false`. In this economical mode, the `t4g.small` NAT instance can also run Nginx as the only public reverse proxy when explicitly enabled. It performs IP forwarding, NAT masquerading, and private-subnet egress. `nginx_upstream` is an explicit Terraform variable for the reachable Traefik/k3s ingress `host:port`; while it is empty, Nginx starts normally and returns HTTP 503 rather than inventing an upstream address.

The NAT security group exposes HTTP/80 publicly and exposes HTTPS/443 only when `nginx_tls_enabled=true`. It permits traffic from private app and database CIDRs needed for NAT forwarding. SSH is not opened. The app security group permits ingress only from the NAT Nginx security group in economical mode; PostgreSQL remains limited to the app security group.

Two separate Nginx EC2 instances are deliberately not used: they add recurring compute, public IPv4, and EBS cost without being a project requirement.

For a timed R5 integration-test or grading demonstration, use `enable_alb = true`. This creates an internet-facing ALB in both public AZs, an IP target group, and an HTTP listener. The target group checks `GET /readyz` and is intended for registration by AWS Load Balancer Controller or another documented k3s target-registration workflow. In this mode the app ingress port accepts traffic only from the ALB security group. A supplied issued ACM certificate ARN creates an ALB HTTPS listener; Terraform does not create a fake certificate. Without a domain and issued ACM certificate, HTTPS is not ready.

## Consequences

The economical mode has one public ingress/NAT instance and therefore one availability-zone and instance-level point of failure. It does not provide the same availability as an ALB spread across two AZs. A `t4g.small` has more memory headroom than the former `t4g.nano`, but Nginx, NAT, and burst-credit behavior still need monitoring. Stopping the NAT instance can save running-instance cost, but removes internet egress from private subnets and also removes the economical ingress path.

The demonstration mode adds cost for the duration it exists. It must be kept short and evaluated with current regional prices; the $15 cap is a constraint, not a guarantee. Costs can also arise from public IPv4 addresses, EBS volumes, traffic, ALB LCUs, and other resources. Stopping an instance does not automatically remove EBS, public IPv4, or other billable resources.

## R5 verification procedure

1. Deploy k3s workloads in at least two replicas/nodes where the project design supports it, and configure their readiness probe and ingress backend to `/readyz`.
2. In demonstration mode, register the reachable ingress/pod IP targets in the Terraform-created IP target group through AWS Load Balancer Controller or the chosen integration. Confirm target health and request the ALB endpoint's `/readyz`.
3. Delete or stop one application pod and confirm another healthy target continues to answer. For a node-failure test, drain/stop a node only after capacity exists elsewhere, then confirm target health and requests recover through the ALB.
4. For HTTPS, use an owned domain and an issued ACM certificate in `eu-central-1`, pass its ARN as `acm_certificate_arn`, and test port 443. No certificate/domain means this test cannot be claimed as complete.

The Terraform plan alone cannot prove target registration, actual readiness, node failover, DNS validation, or certificate issuance.
