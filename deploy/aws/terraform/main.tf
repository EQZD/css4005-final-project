locals {
  public_subnets = {
    "${var.availability_zones[0]}" = "10.126.1.0/24"
    "${var.availability_zones[1]}" = "10.126.2.0/24"
  }

  app_subnets = {
    "${var.availability_zones[0]}" = "10.126.11.0/24"
    "${var.availability_zones[1]}" = "10.126.12.0/24"
  }

  db_subnets = {
    "${var.availability_zones[0]}" = "10.126.21.0/24"
    "${var.availability_zones[1]}" = "10.126.22.0/24"
  }

  alb_https_enabled = var.enable_alb && var.acm_certificate_arn != null && trimspace(var.acm_certificate_arn) != ""
}

# Networking
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name    = "${var.project_name}-vpc"
    Project = var.project_name
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-igw"
  }
}

resource "aws_subnet" "public" {
  for_each = local.public_subnets

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.key
  cidr_block              = each.value
  map_public_ip_on_launch = true

  tags = {
    Name                                = "${var.project_name}-public-${each.key}"
    Tier                                = "public"
    "kubernetes.io/role/elb"            = "1"
    "kubernetes.io/cluster/ci-akim-eks" = "shared"
  }
}

resource "aws_subnet" "app" {
  for_each = local.app_subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value

  tags = {
    Name = "${var.project_name}-app-${each.key}"
    Tier = "app"
  }
}

resource "aws_subnet" "db" {
  for_each = local.db_subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value

  tags = {
    Name = "${var.project_name}-db-${each.key}"
    Tier = "database"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${var.project_name}-public-rt"
  }
}

resource "aws_route_table" "app" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-app-rt"
  }
}

resource "aws_route_table" "db" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-db-rt"
  }
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "app" {
  for_each = aws_subnet.app

  subnet_id      = each.value.id
  route_table_id = aws_route_table.app.id
}

resource "aws_route_table_association" "db" {
  for_each = aws_subnet.db

  subnet_id      = each.value.id
  route_table_id = aws_route_table.db.id
}

data "aws_partition" "current" {}

# Keep application and database S3 traffic on the AWS network instead of
# sending it through the NAT instance. The endpoint policy is a boundary for
# the existing uploads/backup bucket; each workload's IAM policy remains the
# authority that grants its narrower prefix-level permissions.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.app.id, aws_route_table.db.id]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "BucketMetadataAndScopedListing"
        Effect    = "Allow"
        Principal = "*"
        Action    = ["s3:GetBucketLocation", "s3:ListBucket", "s3:ListBucketVersions"]
        Resource  = aws_s3_bucket.uploads.arn
      },
      {
        Sid       = "ApplicationAndDatabaseObjectPrefixes"
        Effect    = "Allow"
        Principal = "*"
        Action    = ["s3:AbortMultipartUpload", "s3:DeleteObject", "s3:DeleteObjectVersion", "s3:GetObject", "s3:PutObject"]
        Resource  = ["${aws_s3_bucket.uploads.arn}/items/*", "${aws_s3_bucket.uploads.arn}/postgres/*"]
      },
      {
        Sid       = "EcrImageLayers"
        Effect    = "Allow"
        Principal = "*"
        Action    = ["s3:GetObject"]
        Resource  = ["arn:${data.aws_partition.current.partition}:s3:::prod-${data.aws_region.current.name}-starport-layer-bucket/*"]
      }
    ]
  })

  tags = {
    Name    = "${var.project_name}-s3-gateway-endpoint"
    Project = var.project_name
  }
}

# Security groups
resource "aws_security_group" "lb" {
  count = var.enable_alb ? 1 : 0

  name        = "${var.project_name}-lb-sg"
  description = "Allow public HTTP and HTTPS traffic to the load balancer"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "HTTP traffic to Kubernetes ingress"
    from_port   = var.ingress_port
    to_port     = var.ingress_port
    protocol    = "tcp"
    cidr_blocks = ["10.126.11.0/24", "10.126.12.0/24"]
  }

  tags = {
    Name = "${var.project_name}-lb-sg"
  }
}

# Keep the HTTPS network path coupled to the HTTPS listener condition. This is
# separate from the HTTP ingress block so a plan explicitly shows TCP/443 when
# (and only when) an issued ACM certificate ARN enables the listener.
resource "aws_vpc_security_group_ingress_rule" "lb_https" {
  count = local.alb_https_enabled ? 1 : 0

  security_group_id = aws_security_group.lb[0].id
  description       = "Public HTTPS for the ACM-backed ALB listener"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
}

#trivy:ignore:AVD-AWS-0104:exp:2027-12-11
# NAT must forward private-subnet traffic to arbitrary public destinations. Its
# egress is intentionally unrestricted for that routing function.
resource "aws_security_group" "nat" {
  name        = "${var.project_name}-nat-sg"
  description = "Allow NAT traffic from private subnets"
  vpc_id      = aws_vpc.main.id

  dynamic "ingress" {
    for_each = var.enable_nat_public_proxy ? [1] : []

    content {
      description = "Public HTTP reverse proxy when the NAT ingress mode is selected"
      from_port   = 80
      to_port     = 80
      protocol    = "tcp"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }

  dynamic "ingress" {
    for_each = var.enable_nat_public_proxy && var.nginx_tls_enabled ? [1] : []

    content {
      description = "Public HTTPS reverse proxy when TLS files are provisioned"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }

  ingress {
    description = "Traffic from private subnets"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [
      "10.126.11.0/24",
      "10.126.12.0/24",
      "10.126.21.0/24",
      "10.126.22.0/24"
    ]
  }

  egress {
    description = "Outbound internet traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-nat-sg"
  }
}

# App ingress is managed only by standalone aws_vpc_security_group_ingress_rule
# resources below; inline ingress is an authoritative set and would revoke the
# separately managed NAT proxy rule. Existing self ingress is therefore left
# in place while NAT/ALB ingress remains explicitly Terraform-managed.
#trivy:ignore:AVD-AWS-0104:exp:2027-12-11
# Application nodes need HTTPS to external APIs, package registries, and AWS
# public endpoints through the existing NAT instance.
resource "aws_security_group" "app" {
  name        = "${var.project_name}-app-sg"
  description = "Allow application traffic only from load balancer"
  vpc_id      = aws_vpc.main.id

  egress {
    description = "Kubernetes node-to-node traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    self        = true
  }

  egress {
    description = "HTTPS outbound through NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "DNS UDP to the VPC resolver"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "DNS TCP to the VPC resolver"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "PostgreSQL to database subnets"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.126.21.0/24", "10.126.22.0/24"]
  }

  tags = {
    Name = "${var.project_name}-app-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  count = var.enable_alb ? 1 : 0

  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.lb[0].id
  description                  = "Kubernetes ingress traffic from the demonstration ALB"
  from_port                    = var.ingress_port
  to_port                      = var.ingress_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "app_from_nat_proxy" {
  count = var.enable_alb ? 0 : 1

  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.nat.id
  description                  = "Kubernetes ingress traffic from the economical NAT-instance Nginx proxy"
  from_port                    = var.traefik_nodeport
  to_port                      = var.traefik_nodeport
  ip_protocol                  = "tcp"
}

#trivy:ignore:AVD-AWS-0104:exp:2027-12-11
# Database nodes use HTTPS through NAT for Secrets Manager, S3 backups/WAL,
# SSM, and OS package repositories; inbound PostgreSQL remains SG-restricted.
resource "aws_security_group" "db" {
  name        = "${var.project_name}-db-sg"
  description = "Allow PostgreSQL only from application tier"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "PostgreSQL from application tier"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }

  ingress {
    description = "PostgreSQL replication between DB nodes"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    self        = true
  }

  egress {
    description = "PostgreSQL replication between DB nodes"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    self        = true
  }

  egress {
    description = "HTTPS outbound through NAT"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-db-sg"
  }
}

# NAT instance
# Note: this is a single NAT instance in eu-central-1a, shared by both AZs.
data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-*-arm64"]
  }

  filter {
    name   = "architecture"
    values = ["arm64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_instance" "nat" {
  ami                         = "ami-037fd8ff73c52bfa9"
  instance_type               = "t4g.small"
  subnet_id                   = aws_subnet.public["eu-central-1a"].id
  vpc_security_group_ids      = [aws_security_group.nat.id]
  iam_instance_profile        = aws_iam_instance_profile.nat_ssm.name
  associate_public_ip_address = true
  source_dest_check           = false

  user_data = <<-EOF
    #!/bin/bash
    set -Eeuo pipefail

    # Keep DNF's peak memory use bounded on the NAT instance. The custom
    # nat-setup.service rebuilds its rules after boot, so iptables-services is
    # unnecessary. Install only missing commands in small transactions.
    DNF_OPTIONS=(--setopt=install_weak_deps=False --setopt=keepcache=False --setopt=max_parallel_downloads=1)
    if ! command -v ip >/dev/null 2>&1; then
      dnf "$${DNF_OPTIONS[@]}" install -y iproute
    fi
    if ! command -v iptables >/dev/null 2>&1; then
      dnf "$${DNF_OPTIONS[@]}" install -y iptables-nft
    fi
    command -v iptables >/dev/null

    cat > /etc/sysctl.d/99-nat.conf <<'SYSCTL'
    net.ipv4.ip_forward = 1
    SYSCTL
    echo 1 > /proc/sys/net/ipv4/ip_forward

    install -d -m 0755 /usr/local/sbin
    cat > /usr/local/sbin/nat-setup <<'NAT_SETUP'
    ${templatefile("${path.module}/scripts/nat-setup.sh.tftpl", {
  app_cidr_a = local.app_subnets[var.availability_zones[0]]
  app_cidr_b = local.app_subnets[var.availability_zones[1]]
  db_cidr_a  = local.db_subnets[var.availability_zones[0]]
  db_cidr_b  = local.db_subnets[var.availability_zones[1]]
})}
    NAT_SETUP
    chmod 0750 /usr/local/sbin/nat-setup

    /usr/local/sbin/nat-setup

    cat > /etc/systemd/system/nat-setup.service <<'SERVICE'
    [Unit]
    Description=Configure persistent NAT forwarding rules
    After=network-online.target
    Wants=network-online.target

    [Service]
    Type=oneshot
    ExecStart=/usr/local/sbin/nat-setup
    RemainAfterExit=yes

    [Install]
    WantedBy=multi-user.target
    SERVICE
    systemctl daemon-reload
    systemctl enable --now nat-setup.service

    # Nginx is not needed for packet forwarding. Install it in a separate,
    # smaller transaction after NAT is already configured and persistent.
    dnf --setopt=install_weak_deps=False --setopt=keepcache=False --setopt=max_parallel_downloads=1 install -y nginx
    command -v nginx >/dev/null

    NGINX_UPSTREAM=${jsonencode(var.nginx_upstream)}
    NGINX_TLS_ENABLED=${var.nginx_tls_enabled}
    NGINX_TLS_CERTIFICATE=${jsonencode(var.nginx_tls_certificate_path)}
    NGINX_TLS_CERTIFICATE_KEY=${jsonencode(var.nginx_tls_certificate_key_path)}

    cat > /etc/nginx/conf.d/cost-optimized-ingress.conf <<'NGINX'
    # Managed by Terraform. Set var.nginx_upstream to a reachable Traefik/k3s ingress host:port.
    server {
        listen 80 default_server;
        server_name _;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "SAMEORIGIN" always;
        add_header Referrer-Policy "strict-origin-when-cross-origin" always;

        location / {
            return 503 "Kubernetes ingress upstream is not configured.\n";
        }
    }
    NGINX

    if [ -n "$NGINX_UPSTREAM" ]; then
      cat > /etc/nginx/conf.d/cost-optimized-ingress.conf <<NGINX
    # Managed by Terraform. The upstream is deliberately supplied as a Terraform variable.
    server {
        listen 80 default_server;
        server_name _;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "SAMEORIGIN" always;
        add_header Referrer-Policy "strict-origin-when-cross-origin" always;

        location / {
            proxy_pass http://$NGINX_UPSTREAM;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_set_header X-Real-IP \$remote_addr;
            proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto \$scheme;
            proxy_set_header X-Forwarded-Host \$host;
        }
    }
    NGINX
    fi

    if [ "$NGINX_TLS_ENABLED" = "true" ] && [ -f "$NGINX_TLS_CERTIFICATE" ] && [ -f "$NGINX_TLS_CERTIFICATE_KEY" ] && [ -n "$NGINX_UPSTREAM" ]; then
      cat >> /etc/nginx/conf.d/cost-optimized-ingress.conf <<NGINX
    server {
        listen 443 ssl;
        server_name _;
        ssl_certificate $NGINX_TLS_CERTIFICATE;
        ssl_certificate_key $NGINX_TLS_CERTIFICATE_KEY;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "SAMEORIGIN" always;
        add_header Referrer-Policy "strict-origin-when-cross-origin" always;

        location / {
            proxy_pass http://$NGINX_UPSTREAM;
            proxy_http_version 1.1;
            proxy_set_header Host \$host;
            proxy_set_header X-Real-IP \$remote_addr;
            proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto \$scheme;
            proxy_set_header X-Forwarded-Host \$host;
        }
    }
    NGINX
    elif [ "$NGINX_TLS_ENABLED" = "true" ] && [ -f "$NGINX_TLS_CERTIFICATE" ] && [ -f "$NGINX_TLS_CERTIFICATE_KEY" ]; then
      cat >> /etc/nginx/conf.d/cost-optimized-ingress.conf <<NGINX
    server {
        listen 443 ssl;
        server_name _;
        ssl_certificate $NGINX_TLS_CERTIFICATE;
        ssl_certificate_key $NGINX_TLS_CERTIFICATE_KEY;
        location / {
            return 503 "Kubernetes ingress upstream is not configured.\\n";
        }
    }
    NGINX
    elif [ "$NGINX_TLS_ENABLED" = "true" ]; then
      echo "TLS requested but certificate files are absent; Nginx will serve HTTP only despite the open security-group port." >&2
    fi

    nginx -t
    systemctl enable --now nginx
  EOF

tags = {
  Name = "${var.project_name}-nat"
}
}

resource "aws_route" "app_nat" {
  route_table_id         = aws_route_table.app.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}

resource "aws_route" "db_nat" {
  route_table_id         = aws_route_table.db.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}

# Public Application Load Balancer
resource "aws_lb" "main" {
  count = var.enable_alb ? 1 : 0

  name               = "${var.project_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.lb[0].id]
  subnets            = [for subnet in aws_subnet.public : subnet.id]

  depends_on = [aws_route_table_association.public]

  tags = {
    Name = "${var.project_name}-alb"
  }
}

resource "aws_lb_target_group" "app" {
  count = var.enable_alb ? 1 : 0

  name        = "${var.project_name}-app-tg"
  port        = var.ingress_port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.main.id

  health_check {
    enabled             = true
    protocol            = "HTTP"
    path                = "/readyz"
    port                = "traffic-port"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name = "${var.project_name}-app-tg"
  }
}

resource "aws_lb_listener" "http" {
  count = var.enable_alb ? 1 : 0

  load_balancer_arn = aws_lb.main[0].arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app[0].arn
  }
}

resource "aws_lb_listener" "https" {
  count = local.alb_https_enabled ? 1 : 0

  load_balancer_arn = aws_lb.main[0].arn
  port              = 443
  protocol          = "HTTPS"
  certificate_arn   = var.acm_certificate_arn
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app[0].arn
  }
}

# Database network ACL
resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = [for subnet in aws_subnet.db : subnet.id]

  ingress {
    protocol   = "tcp"
    rule_no    = 100
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 5432
    to_port    = 5432
  }

  ingress {
    protocol   = "tcp"
    rule_no    = 110
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 1024
    to_port    = 65535
  }

  ingress {
    protocol   = "tcp"
    rule_no    = 120
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }

  egress {
    protocol   = "tcp"
    rule_no    = 100
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 5432
    to_port    = 5432
  }

  egress {
    protocol   = "tcp"
    rule_no    = 110
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 1024
    to_port    = 65535
  }

  egress {
    protocol   = "tcp"
    rule_no    = 120
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 443
    to_port    = 443
  }

  tags = {
    Name = "${var.project_name}-db-nacl"
  }
}
