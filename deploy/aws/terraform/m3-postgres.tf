locals {
  postgres_secret_arn        = aws_secretsmanager_secret.db.arn
  postgres_secret_kms_key_id = try(trimspace(aws_secretsmanager_secret.db.kms_key_id), "")
  backup_bucket_arn          = aws_s3_bucket.uploads.arn
  db_az_primary              = var.availability_zones[0]
  db_az_replica              = var.availability_zones[1]
}

data "aws_kms_key" "postgres_secret" {
  count  = var.enable_m3_postgres && local.postgres_secret_kms_key_id != "" ? 1 : 0
  key_id = local.postgres_secret_kms_key_id
}

resource "aws_iam_role" "postgres" {
  count = var.enable_m3_postgres ? 1 : 0
  name  = "${var.project_name}-postgres-node"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "postgres_ssm" {
  count      = var.enable_m3_postgres ? 1 : 0
  role       = aws_iam_role.postgres[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "postgres_runtime" {
  count = var.enable_m3_postgres ? 1 : 0
  name  = "postgres-runtime-secret-and-backup"
  role  = aws_iam_role.postgres[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"], Resource = local.postgres_secret_arn },
      { Effect = "Allow", Action = ["s3:ListBucket", "s3:ListBucketVersions"], Resource = local.backup_bucket_arn, Condition = { StringLike = { "s3:prefix" = ["postgres/*"] } } },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:DeleteObjectVersion", "s3:AbortMultipartUpload"], Resource = "${local.backup_bucket_arn}/postgres/*" },
      { Effect = "Allow", Action = ["cloudwatch:PutMetricData"], Resource = "*", Condition = { StringEquals = { "cloudwatch:namespace" = "CSS4005/PostgreSQL" } } }
    ]
  })
}

resource "aws_iam_instance_profile" "postgres" {
  count = var.enable_m3_postgres ? 1 : 0
  name  = "${var.project_name}-postgres-node"
  role  = aws_iam_role.postgres[0].name
}

# Daily crash-consistent EBS snapshots of both database hosts, retained for
# fourteen days. WAL archives and physical/logical backups remain the finer
# grained recovery path for the 15-minute RPO.
resource "aws_iam_role" "postgres_snapshot_lifecycle" {
  count = var.enable_m3_postgres ? 1 : 0
  name  = "${var.project_name}-postgres-dlm"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "dlm.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "postgres_snapshot_lifecycle" {
  count      = var.enable_m3_postgres ? 1 : 0
  role       = aws_iam_role.postgres_snapshot_lifecycle[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "postgres_data" {
  count              = var.enable_m3_postgres ? 1 : 0
  description        = "Daily 14 day EBS snapshots for ${var.project_name} database nodes"
  execution_role_arn = aws_iam_role.postgres_snapshot_lifecycle[0].arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags = {
      Project          = var.project_name
      SnapshotSchedule = "m3-postgres"
    }

    schedule {
      name = "daily-retain-14-days"

      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["00:00"]
      }

      retain_rule { count = 14 }

      tags_to_add = {
        Project = var.project_name
        Backup  = "m3-postgres-daily"
      }
    }
  }

  depends_on = [aws_iam_role_policy_attachment.postgres_snapshot_lifecycle]
}

resource "aws_cloudwatch_metric_alarm" "postgres_replication_lag" {
  count               = var.enable_m3_postgres ? 1 : 0
  alarm_name          = "${var.project_name}-postgres-replication-lag-over-15m"
  alarm_description   = "PostgreSQL streaming replication lag reached the variant RPO limit."
  namespace           = "CSS4005/PostgreSQL"
  metric_name         = "ReplicationLagSeconds"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 900
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "breaching"
  dimensions          = { Project = var.project_name }
  alarm_actions       = [aws_sns_topic.project_budget.arn]
  ok_actions          = [aws_sns_topic.project_budget.arn]
}

resource "aws_cloudwatch_dashboard" "postgres" {
  count          = var.enable_m3_postgres ? 1 : 0
  dashboard_name = "${var.project_name}-postgres"
  dashboard_body = jsonencode({
    widgets = [{
      type = "metric", x = 0, y = 0, width = 12, height = 6,
      properties = {
        title  = "PostgreSQL replication lag (seconds)"
        region = data.aws_region.current.name
        metrics = [[
          "CSS4005/PostgreSQL", "ReplicationLagSeconds", "Project", var.project_name,
          { stat = "Maximum", period = 60 }
        ]]
      }
    }]
  })
}

resource "aws_iam_role_policy" "postgres_kms_secret" {
  count = var.enable_m3_postgres && local.postgres_secret_kms_key_id != "" ? 1 : 0
  name  = "decrypt-db-secret"
  role  = aws_iam_role.postgres[0].id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = ["kms:Decrypt"], Resource = data.aws_kms_key.postgres_secret[0].arn }]
  })
}

resource "aws_instance" "postgres_primary" {
  count                       = var.enable_m3_postgres ? 1 : 0
  ami                         = "ami-037fd8ff73c52bfa9"
  instance_type               = var.postgres_instance_type
  subnet_id                   = aws_subnet.db[local.db_az_primary].id
  vpc_security_group_ids      = [aws_security_group.db.id]
  iam_instance_profile        = aws_iam_instance_profile.postgres[0].name
  associate_public_ip_address = false
  user_data_base64 = base64gzip(templatefile("${path.module}/scripts/postgres-primary.sh.tftpl", {
    region                 = data.aws_region.current.name
    secret_arn             = local.postgres_secret_arn
    db_cidr_primary        = local.db_subnets[local.db_az_primary]
    db_cidr_replica        = local.db_subnets[local.db_az_replica]
    app_cidr_primary       = local.app_subnets[local.db_az_primary]
    app_cidr_replica       = local.app_subnets[local.db_az_replica]
    backup_bucket          = aws_s3_bucket.uploads.bucket
    retention_days         = var.postgres_backup_retention_days
    password_policy_source = file("${path.module}/scripts/password-policy.c")
    status_script          = file("${path.root}/../../../scripts/m3-db-status.sh")
    restore_script         = file("${path.root}/../../../scripts/m3-restore-test.sh")
    logical_restore_script = file("${path.root}/../../../scripts/m3-logical-restore-test.sh")
    failover_script        = file("${path.root}/../../../scripts/m3-failover-drill.sh")
    role_policy_script     = file("${path.root}/../../../scripts/m3-role-policy-check.sh")
    backup_script = templatefile("${path.module}/scripts/postgres-backup.sh.tftpl", {
      region         = data.aws_region.current.name
      backup_bucket  = aws_s3_bucket.uploads.bucket
      retention_days = var.postgres_backup_retention_days
    })
    replication_metrics_script = templatefile("${path.module}/scripts/postgres-metrics.sh.tftpl", {
      region       = data.aws_region.current.name
      project_name = var.project_name
    })
  }))
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 16
  }
  ebs_block_device {
    device_name = "/dev/sdf"
    encrypted   = true
    volume_type = "gp3"
    volume_size = var.postgres_data_volume_gib
  }
  volume_tags = {
    Project          = var.project_name
    SnapshotSchedule = "m3-postgres"
  }
  depends_on = [
    aws_iam_role_policy_attachment.postgres_ssm,
    aws_iam_role_policy.postgres_runtime,
    aws_iam_role_policy.postgres_kms_secret,
  ]
  tags = { Name = "${var.project_name}-postgres-primary", Role = "postgres-primary", AZ = local.db_az_primary }
}

resource "aws_instance" "postgres_replica" {
  count                       = var.enable_m3_postgres ? 1 : 0
  ami                         = "ami-037fd8ff73c52bfa9"
  instance_type               = var.postgres_instance_type
  subnet_id                   = aws_subnet.db[local.db_az_replica].id
  vpc_security_group_ids      = [aws_security_group.db.id]
  iam_instance_profile        = aws_iam_instance_profile.postgres[0].name
  associate_public_ip_address = false
  user_data_base64 = base64gzip(templatefile("${path.module}/scripts/postgres-replica.sh.tftpl", {
    region                 = data.aws_region.current.name
    secret_arn             = local.postgres_secret_arn
    primary_ip             = aws_instance.postgres_primary[0].private_ip
    db_cidr_primary        = local.db_subnets[local.db_az_primary]
    db_cidr_replica        = local.db_subnets[local.db_az_replica]
    backup_bucket          = aws_s3_bucket.uploads.bucket
    password_policy_source = file("${path.module}/scripts/password-policy.c")
    status_script          = file("${path.root}/../../../scripts/m3-db-status.sh")
    restore_script         = file("${path.root}/../../../scripts/m3-restore-test.sh")
    logical_restore_script = file("${path.root}/../../../scripts/m3-logical-restore-test.sh")
    failover_script        = file("${path.root}/../../../scripts/m3-failover-drill.sh")
    role_policy_script     = file("${path.root}/../../../scripts/m3-role-policy-check.sh")
    backup_script = templatefile("${path.module}/scripts/postgres-backup.sh.tftpl", {
      region         = data.aws_region.current.name
      backup_bucket  = aws_s3_bucket.uploads.bucket
      retention_days = var.postgres_backup_retention_days
    })
  }))
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 16
  }
  ebs_block_device {
    device_name = "/dev/sdf"
    encrypted   = true
    volume_type = "gp3"
    volume_size = var.postgres_data_volume_gib
  }
  volume_tags = {
    Project          = var.project_name
    SnapshotSchedule = "m3-postgres"
  }
  depends_on = [
    aws_instance.postgres_primary,
    aws_iam_role_policy_attachment.postgres_ssm,
    aws_iam_role_policy.postgres_runtime,
    aws_iam_role_policy.postgres_kms_secret,
  ]
  tags = { Name = "${var.project_name}-postgres-replica", Role = "postgres-replica", AZ = local.db_az_replica }
}

output "postgres_primary_private_ip" { value = var.enable_m3_postgres ? aws_instance.postgres_primary[0].private_ip : null }
output "postgres_replica_private_ip" { value = var.enable_m3_postgres ? aws_instance.postgres_replica[0].private_ip : null }
