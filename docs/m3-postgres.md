# M3: self-hosted PostgreSQL primary and standby

## Rubric and design

R7 says: "Primary + replica in 2 zones ...; 3 roles with denied actions; password policy rejecting weak passwords; backups meeting RPO; restore test and failover drill timed vs RTO; managed-vs-self-hosted comparison."

Terraform adds two ARM64 Amazon Linux 2023 EC2 instances only when
`enable_m3_postgres=true`: primary in the first existing DB subnet/AZ, physical
streaming standby in the second. Both use the existing DB Security Group,
database secret and uploads bucket. No M2 network, secret, bucket or security
group is duplicated. TCP/5432 is reachable only from the app security group and
the DB security group itself. Instances have no public IP, require IMDSv2, use
SSM, and have encrypted root and data EBS. There is no SSH access.

## Secret bootstrap

Before deployment, put one JSON value in the existing database secret, using a
local file that is ignored by Git. Required schema:

```json
{
  "db_name": "campus",
  "admin_password": "<unique-password-at-least-15-characters>",
  "app_rw_password": "<unique-password-at-least-15-characters>",
  "app_ro_password": "<unique-password-at-least-15-characters>",
  "replication_password": "<unique-password-at-least-15-characters>"
}
```

Generate unique random values locally; do not put them in Terraform variables,
outputs, command arguments, user data, or Git. Populate the existing secret
through AWS Secrets Manager before launching nodes. Bootstrap fetches it using
the EC2 role, writes a mode-0600 file briefly under `/run`, creates SQL with
escaped literals, then removes the temporary JSON and SQL. The replication
password is retained in a mode-0600 `.pgpass` on encrypted data EBS so streaming
and physical backups can reconnect. Terraform state/user data contain the
secret ARN, never the secret value.

The bootstrap validates all four passwords before creating roles. It installs
the AL2023 `postgresql15-server-devel` headers, compiles and loads
`m3_password_policy`, which rejects password changes shorter than 15
characters and rejects pre-hashed password input that would bypass the length
check. Passwords may contain any characters; special characters are not
required. This custom PostgreSQL hook must compile against the selected AL2023
PostgreSQL 15 development headers; that is an AWS boot-time check, not tested
locally here.

## Roles and denied actions

| Role | Allowed | Explicitly absent / denied |
|---|---|---|
| `admin` | Owns the application database; `CREATEDB` and `CREATEROLE` for planned maintenance | Not `SUPERUSER`, `BYPASSRLS`, or `REPLICATION`; no access from public networks |
| `app_rw` | `CONNECT`; `USAGE` on `public`; DML on application tables and sequence usage; default-created tables readable by `app_ro` | No schema/table `CREATE`, `CREATEDB`, `CREATEROLE`, `REPLICATION`, or superuser; no database ownership |
| `app_ro` | `CONNECT`, `USAGE`, and SELECT on migrated application tables | No schema CREATE or write grants; no elevated role attributes |
| `replicator` | `LOGIN`, `REPLICATION`, limited connections; used only for physical streaming/base backups | No database ownership, `CREATEDB`, `CREATEROLE`, or superuser |

Run `sudo /usr/local/sbin/m3-role-policy-check` on primary after bootstrap to
check role attributes, denied schema/table and database creation, the
short-password rejection hook, app role denial of `CREATEROLE`, and current
read-only table grants.

`REVOKE ALL ON DATABASE ... FROM PUBLIC` removes inherited public access.
Schema creation runs as a one-shot Kubernetes migration Job using a separate
service account and a migration-only Secrets Manager value. It contains the
admin credential and restricted app login: admin creates new objects and
grants their permissions, while `app_rw` grants read-only access on any
pre-existing tables it owns. The application identity cannot read this secret.
The app runs with `AUTO_CREATE_SCHEMA=false` and receives only data operations.

## Deployment and application connection

**Live migration connectivity correction (11 Dec 2026):** the migration Job
reached the primary but PostgreSQL rejected `admin` from pod address
`10.126.12.125`. The primary had `ssl=off` and no HBA entry for that role from
the application subnets. The live HBA file now has SCRAM rules for `admin` to
`campus` from `10.126.11.0/24` and `10.126.12.0/24`; `pg_reload_conf()` returned
true and PostgreSQL parsed both rules without errors. The Terraform primary
bootstrap template now contains the same restricted rules. A new CI commit is
still needed to rerun the migration Job and verify the full rollout.

**Network precondition discovered in the current M2 code/state:** the existing
DB network ACL allows TCP/5432 and ephemeral ports only to/from `10.126.0.0/16`.
The DB instances need HTTPS through the existing NAT for package repositories,
Secrets Manager, S3 and SSM; the ACL's implicit deny blocks that path. The
security group allows outbound HTTPS, but a security group cannot override a
network ACL. I have not changed this existing M2 resource. M3 is therefore not
bootable until the ACL is deliberately updated (or equivalent private service
endpoints and corresponding ACL access are configured). A minimal NAT path
needs TCP/443 egress to the required AWS/repository destinations and return
ephemeral TCP ingress; retain the DB security group's stateful restrictions.
This must appear as a separate reviewed M2 network change before deployment.

Review, then apply only after the database secret has been filled:

```powershell
Set-Location deploy/aws/terraform
terraform plan -var='enable_m3_postgres=true'
terraform apply -var='enable_m3_postgres=true'
terraform output postgres_primary_private_ip
terraform output postgres_replica_private_ip
```

Do not apply unless the plan contains only the two M3 nodes, M3 role/profile/
policies, and their encrypted EBS, with no unexpected M2 changes. The primary
private IP is the initial application endpoint. Configure the app's existing
Secret with `DB_URL=postgresql+psycopg://app_rw:${DB_PASSWORD}@<primary-private-ip>:5432/campus`
and `DB_PASSWORD` equal to `app_rw_password`; the application URL-encodes the
password placeholder. Never place the actual password in a ConfigMap. If the
secret's `db_name` differs from `campus`, use that value in the URL.

## Replication and RPO monitoring

Primary has `wal_level=replica`, SCRAM authentication, a dedicated replication
role, and a `pg_hba.conf` entry scoped to the replica DB subnet. Replica is
seeded with `pg_basebackup -R` after retrying for up to ten minutes for primary
readiness, then follows the primary using streaming replication. `hot_standby`
allows read-only queries. This is asynchronous replication; it is not automatic
failover and acknowledged transactions can be lost if primary fails before
the standby replays them.

Run from an SSM shell on either node:

```bash
sudo /usr/local/sbin/m3-db-status
sudo -u postgres psql -X -d postgres -c "SELECT pg_is_in_recovery()"
```

On primary, `pg_stat_replication` must show `state=streaming`; inspect
`write_lag`, `flush_lag`, `replay_lag` and compare `replay_lsn` with the replica.
On replica, `pg_stat_wal_receiver.status` should be `streaming`. For an RPO
check, record a committed marker on primary, wait for it to appear on replica,
and measure end-to-end lag. Repeat during load and after an interruption; a
single green query does not prove an RPO guarantee.

## Backups, WAL archive, retention, restore

The active primary uploads completed WAL segments to
`s3://<existing-bucket>/postgres/wal/` using `archive_timeout=60s`. Both nodes
have an hourly systemd timer; the backup script exits on a standby and runs
`pg_basebackup` only on the writable primary, syncing its physical directory
to `postgres/basebackup/<UTC timestamp>/`. It also writes a custom-format
`pg_dump` to `postgres/logical/<UTC timestamp>/`. A DLM policy snapshots the
tagged PostgreSQL EBS volumes daily and retains 14 snapshots. Following promotion, the former
standby begins producing backups at its next timer tick. This
uses the existing versioned, encrypted bucket; IAM is limited to that bucket's
`postgres/` prefix. A daily-age cleanup runs with the backup job and deletes
objects and noncurrent versions older than 14 days under that prefix only. It
does not change the M2 bucket lifecycle configuration. Failed archival must be
treated as an RPO incident: alert/inspect PostgreSQL logs, S3 permissions, and
`pg_stat_archiver` (`failed_count`, `last_failed_time`).

Check backup and archive activity:

```bash
sudo systemctl list-timers m3-postgres-backup.timer
sudo systemctl start m3-postgres-backup.service
sudo -u postgres psql -X -d postgres -c "SELECT archived_count, last_archived_wal, last_archived_time, failed_count, last_failed_time FROM pg_stat_archiver"
aws s3 ls "s3://<existing-bucket>/postgres/basebackup/" --recursive --region eu-central-1
aws s3 ls "s3://<existing-bucket>/postgres/wal/" --region eu-central-1
```

Run a restore test on primary (or an isolated recovery host with the same role
and bucket access), supplying an actual prefix from the listing:

```bash
sudo /usr/local/sbin/m3-restore-test <existing-bucket> postgres/basebackup/<UTC-timestamp>/
sudo /usr/local/sbin/m3-logical-restore-test <existing-bucket> postgres/logical/<UTC-timestamp>/campus.dump
```

The script downloads one backup into an isolated directory, starts it on port
55432 using a temporary loopback-only trust HBA, checks a SQL query, stops it,
and reports elapsed time. It does not alter the live cluster. For point-in-time
recovery on a separate host: sync a base backup, create `recovery.signal`, set
`restore_command = 'aws s3 cp s3://<existing-bucket>/postgres/wal/%f %p --region eu-central-1'`,
set an appropriate `recovery_target_time` if needed, and start PostgreSQL. Keep
the restored host isolated until recovery is verified. Validate this procedure
and WAL continuity in the actual AWS environment before relying on it.

The logical restore creates a temporary database on the selected DB host,
restores the dump, verifies the `items` table, reports elapsed time, and drops
the temporary database. Run it against a replica or isolated recovery host
during a controlled window. It has not yet been run as R7 evidence.

The 14-day cleanup requires `s3:ListBucketVersions` and
`s3:DeleteObjectVersion`, scoped to the existing bucket and `postgres/*`; it
also removes markers to avoid accumulating versions. Check old versions after
the first real cleanup run. Existing bucket versioning drift is reported by
Terraform plan separately; M3 does not change M2 bucket settings.

## Manual failover drill and RTO

There is no automatic failover. First identify and fence the old primary (stop
or isolate it) to prevent split brain. Record failure detection time as Unix
epoch seconds. Connect to the replica through SSM and run:

```bash
sudo /usr/local/sbin/m3-failover-drill <failure-detection-epoch>
```

After promotion, update the app's `DB_URL` to the promoted replica IP, restart
the app deployment, execute a write/read smoke test and `/readyz`, then press
Enter in the drill session. Its reported RTO covers from recorded failure
detection through app recovery. Target is at most 1800 seconds; the script's
promotion duration alone is not the RTO. Record last replayed LSN/timestamp
before promotion and the latest committed marker to quantify data loss/RPO.
Rebuild the former primary as a standby from the new primary before restoring
normal service. Never restart the old primary as writable.

## Managed versus self-hosted comparison

| | Self-hosted EC2 (this milestone) | RDS PostgreSQL |
|---|---|---|
| Coursework fit | Demonstrates OS, WAL, roles, replication, backup/restore and failover operations required by R7 | Less operational work but does not demonstrate a self-managed primary/replica topology |
| Operations | Team patches AL2023/PostgreSQL, handles monitoring, backup verification, fencing, promotion, endpoint changes and recovery | AWS manages database host maintenance, backups and much of the failover orchestration; customer still manages schema, access and recovery validation |
| Availability | Async two-AZ standby; manual failover and a single primary; no quorum/fencing automation | Multi-AZ managed option automates infrastructure failover; exact behavior depends on selected deployment mode |
| Cost | Two `t4g.small` nodes, 60 GiB gp3 total plus data transfer and existing NAT; approximate EC2 compute alone is about $28/month at current eu-central-1 list pricing, so it exceeds the $15 project cap even before storage/NAT | A single `db.t4g.micro` is about $0.019/hour (~$13.90/730h) in eu-central-1 before storage/backup/transfer; Multi-AZ about $0.037/hour (~$27/month), also before storage/other project costs. Not a free HA alternative |

These are list-price estimates, not a bill quote; actual region prices, CPU
credits, backup volume, existing NAT/public IPv4 and data transfer change total.
Use the AWS Pricing Calculator before any live deployment and shut down/remove
M3 compute when the demonstration ends (while preserving desired backup data).

### Credential rotation plan

Create a second restricted login with the same grants, update the app-only
Secrets Manager runtime value to that login, roll the Deployment, and verify
all pods and `/readyz`. Then revoke the former login. The overlap keeps existing
connections working during a rolling restart without exposing the full DB
bootstrap secret to the app role.

## What is and is not proven

Static Terraform and script checks do not prove that AL2023 has every package,
the custom module compiles, IAM access succeeds, replication reaches streaming,
S3 WAL archive is complete, cleanup respects 14 days, recovery works, or RPO /
RTO targets are met. Those require deployment and the timed drills above. The
Terraform plan also performs refresh and may expose the pre-existing M2 S3
versioning discrepancy; do not apply an M2 bucket change to hide that drift.
