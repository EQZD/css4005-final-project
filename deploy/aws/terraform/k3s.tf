# k3s is intentionally optional: a plan of the existing networking stack does
# not begin charging for EC2.  This is a single-server control plane plus one
# worker in each AZ.  It is not etcd HA; see ADR-002.
data "aws_caller_identity" "current" {}

locals {
  k3s_token_parameter_arn = "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter${var.k3s_token_parameter_name}"
}

data "aws_region" "current" {}

resource "aws_iam_role" "k3s_node" {
  count = var.enable_k3s ? 1 : 0

  name = "${var.project_name}-k3s-node"

  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "k3s_node_ssm" {
  count = var.enable_k3s ? 1 : 0
  name  = "read-k3s-bootstrap-token"
  role  = aws_iam_role.k3s_node[0].id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = ["ssm:GetParameter"], Resource = local.k3s_token_parameter_arn }]
  })
}

resource "aws_iam_role_policy_attachment" "k3s_ssm_managed" {
  count      = var.enable_k3s ? 1 : 0
  role       = aws_iam_role.k3s_node[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "uploads_s3" {
  count = var.enable_k3s ? 1 : 0
  name  = "application-uploads-s3"
  role  = aws_iam_role.k3s_node[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:ListBucket"], Resource = aws_s3_bucket.uploads.arn },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "${aws_s3_bucket.uploads.arn}/*" }
    ]
  })
}

resource "aws_iam_role_policy" "secrets_manager_read" {
  count = var.enable_k3s ? 1 : 0
  name  = "read-application-secrets"
  role  = aws_iam_role.k3s_node[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:DescribeSecret", "secretsmanager:GetSecretValue"]
      Resource = [aws_secretsmanager_secret.app.arn, aws_secretsmanager_secret.db.arn]
    }]
  })
}

resource "aws_iam_role" "nat_ssm" {
  name = "${var.project_name}-nat-ssm"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "nat_ssm_managed" {
  role       = aws_iam_role.nat_ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "nat_ssm" {
  name = "${var.project_name}-nat-ssm"
  role = aws_iam_role.nat_ssm.name
}

resource "aws_s3_bucket" "uploads" {
  bucket_prefix = "${var.project_name}-uploads-"
  force_destroy = false
  tags          = { Name = "${var.project_name}-uploads" }
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket                  = aws_s3_bucket.uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_versioning" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  versioning_configuration { status = "Enabled" }
}

# Keep older upload objects inexpensive and bound the lifetime of superseded
# attachment versions. PostgreSQL backups use a separate prefix and retention
# logic because their RPO/RTO lifecycle is managed by the DB backup service.
resource "aws_s3_bucket_lifecycle_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id

  rule {
    id     = "uploads-archive-and-expire-old-versions"
    status = "Enabled"

    filter { prefix = "items/" }

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    noncurrent_version_transition {
      noncurrent_days = 30
      storage_class   = "STANDARD_IA"
    }

    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

resource "aws_secretsmanager_secret" "app" {
  name                    = "${var.project_name}/application"
  recovery_window_in_days = 7
  description             = "Application secret metadata; value is populated manually outside Terraform."
}

resource "aws_secretsmanager_secret" "db" {
  name                    = "${var.project_name}/database"
  recovery_window_in_days = 7
  description             = "Database secret metadata; value is populated manually outside Terraform."
}

resource "aws_iam_instance_profile" "k3s_node" {
  count = var.enable_k3s ? 1 : 0
  name  = "${var.project_name}-k3s-node"
  role  = aws_iam_role.k3s_node[0].name
}

resource "aws_instance" "k3s_server" {
  count                       = var.enable_k3s ? 1 : 0
  ami                         = data.aws_ami.amazon_linux.id
  instance_type               = var.k3s_instance_type
  subnet_id                   = aws_subnet.app[var.availability_zones[0]].id
  vpc_security_group_ids      = [aws_security_group.app.id]
  iam_instance_profile        = aws_iam_instance_profile.k3s_node[0].name
  associate_public_ip_address = false
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    volume_type = "gp3"
    volume_size = 16
    encrypted   = true
  }

  user_data = <<-EOF
    #!/bin/bash
    set -euo pipefail
    dnf install -y curl ca-certificates || true
    command -v aws >/dev/null 2>&1 || dnf install -y awscli-2 || dnf install -y awscli
    command -v aws >/dev/null 2>&1 || { echo 'AWS CLI is required for k3s bootstrap' >&2; exit 1; }
    TOKEN=''
    for attempt in $(seq 1 12); do
      TOKEN=$(aws ssm get-parameter --name '${var.k3s_token_parameter_name}' --with-decryption --query Parameter.Value --output text --region '${data.aws_region.current.name}' 2>/dev/null) && [ -n "$TOKEN" ] && break
      echo "Waiting for SSM bootstrap parameter (attempt $attempt/12)" >&2
      sleep $((attempt * 5))
    done
    [ -n "$TOKEN" ] || { echo 'SSM bootstrap parameter is missing or unreadable' >&2; exit 1; }
    curl -sfL https://get.k3s.io | K3S_TOKEN="$TOKEN" sh -s - server --disable servicelb --node-label topology.kubernetes.io/zone=${var.availability_zones[0]} --write-kubeconfig-mode 0640
    # Private NodePort: reachable only through the app security group.
    cat >/var/lib/rancher/k3s/server/manifests/traefik-nodeport.yaml <<'YAML'
    apiVersion: helm.cattle.io/v1
    kind: HelmChartConfig
    metadata:
      name: traefik
      namespace: kube-system
    spec:
      valuesContent: |-
        service:
          type: NodePort
        ports:
          web:
            port: 8000
            exposedPort: 8000
            nodePort: ${var.traefik_nodeport}
    YAML
  EOF
  tags      = { Name = "${var.project_name}-k3s-server", Role = "k3s-server" }
}

resource "aws_instance" "k3s_worker" {
  for_each                    = var.enable_k3s ? aws_subnet.app : {}
  ami                         = data.aws_ami.amazon_linux.id
  instance_type               = var.k3s_instance_type
  subnet_id                   = each.value.id
  vpc_security_group_ids      = [aws_security_group.app.id]
  iam_instance_profile        = aws_iam_instance_profile.k3s_node[0].name
  associate_public_ip_address = false
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    volume_type = "gp3"
    volume_size = 16
    encrypted   = true
  }

  user_data  = <<-EOF
    #!/bin/bash
    set -euo pipefail
    dnf install -y curl ca-certificates || true
    command -v aws >/dev/null 2>&1 || dnf install -y awscli-2 || dnf install -y awscli
    command -v aws >/dev/null 2>&1 || { echo 'AWS CLI is required for k3s bootstrap' >&2; exit 1; }
    TOKEN=''
    for attempt in $(seq 1 12); do
      TOKEN=$(aws ssm get-parameter --name '${var.k3s_token_parameter_name}' --with-decryption --query Parameter.Value --output text --region '${data.aws_region.current.name}' 2>/dev/null) && [ -n "$TOKEN" ] && break
      sleep $((attempt * 5))
    done
    [ -n "$TOKEN" ] || { echo 'SSM bootstrap parameter is missing or unreadable' >&2; exit 1; }
    for attempt in $(seq 1 30); do
      curl -kfsS --connect-timeout 2 'https://${aws_instance.k3s_server[0].private_ip}:6443/ping' && break
      sleep 5
    done
    curl -kfsS --connect-timeout 5 'https://${aws_instance.k3s_server[0].private_ip}:6443/ping' || { echo 'k3s API server did not become ready' >&2; exit 1; }
    curl -sfL https://get.k3s.io | K3S_URL='https://${aws_instance.k3s_server[0].private_ip}:6443' K3S_TOKEN="$TOKEN" sh -s - agent --node-label topology.kubernetes.io/zone=${each.key}
  EOF
  depends_on = [aws_instance.k3s_server]
  tags       = { Name = "${var.project_name}-k3s-worker-${each.key}", Role = "k3s-worker", AvailabilityZone = each.key }
}
