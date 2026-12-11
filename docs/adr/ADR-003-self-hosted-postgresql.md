# ADR-003: Self-hosted PostgreSQL for M3

**Status:** Accepted for the coursework implementation; deployment remains unverified.

## Context

R7 explicitly requires a primary and replica across two zones, three roles with
denied actions, weak-password rejection, backups meeting RPO, a restore test
and timed failover drill against RTO, plus a managed-versus-self-hosted
comparison. The deployed project already has two private DB subnets, a DB
security group, a bucket and a Secrets Manager database secret.

## Decision

Use two ARM64 Amazon Linux 2023 EC2 instances and PostgreSQL 15: primary in
`eu-central-1a`, asynchronous streaming standby in `eu-central-1b`. Reuse the
existing private subnets, DB security group, bucket and secret. Keep password
values out of Terraform state and user data; fetch them from Secrets Manager
under the DB nodes' instance role. Encrypt root and database EBS and require
IMDSv2. Use SSM only for administration. Archive WAL and hourly physical
backups to the existing S3 bucket under a dedicated `postgres/` prefix with
14-day prefix-scoped cleanup. Failover is an operator-run drill, not an
automated service.

## Alternatives

RDS PostgreSQL Multi-AZ would reduce host maintenance, backup, and failover
operations, but costs more than the coursework's $15/month cap and would not
demonstrate the explicit self-hosted operations in R7. A single EC2 would be
cheaper but violates the two-zone primary/replica requirement. EKS is unrelated
to database HA and adds cost/complexity.

## Consequences and limitations

The team owns patching, package/module compatibility, monitoring, backup
verification, WAL continuity, fencing, promotion, app endpoint changes and
rebuilding the old primary. Async streaming can lose transactions not replayed
at failure. There is no quorum, fencing automation, stable database endpoint,
or proven RPO/RTO until the actual restore and failover drills complete. Hourly
base backups plus 60-second WAL switch target a 15-minute RPO only while
replication/archive health is monitored and verified; they do not alone
guarantee it. Both EC2 instances plus gp3 storage exceed $15/month if left on
full time. Shut down/remove them after the demo and preserve only the required
S3 backups.

## Validation

Terraform plan/validation and static scripts are the pre-deployment checks.
Package availability, bootstrap success, role enforcement, streaming lag, S3
retention, restore duration and end-to-end failover RTO must be measured in
AWS and recorded in the M3 report.
