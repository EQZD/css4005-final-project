output "vpc_id" {
  description = "Project VPC ID"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "Project VPC CIDR"
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "Public subnet IDs"
  value = {
    for az, subnet in aws_subnet.public : az => subnet.id
  }
}

output "app_subnet_ids" {
  description = "Application subnet IDs"
  value = {
    for az, subnet in aws_subnet.app : az => subnet.id
  }
}

output "db_subnet_ids" {
  description = "Database subnet IDs"
  value = {
    for az, subnet in aws_subnet.db : az => subnet.id
  }
}

output "alb_dns_name" {
  description = "Public ALB DNS name in demonstration mode; null in economical mode."
  value       = var.enable_alb ? aws_lb.main[0].dns_name : null
}

output "alb_target_group_arn" {
  description = "Target group ARN for an AWS Load Balancer Controller or other k3s target registration workflow; null in economical mode."
  value       = var.enable_alb ? aws_lb_target_group.app[0].arn : null
}

output "k3s_server_private_ip" {
  description = "Private k3s API server address; null until enable_k3s=true."
  value       = var.enable_k3s ? aws_instance.k3s_server[0].private_ip : null
}

output "k3s_worker_private_ips" {
  description = "Worker private addresses by Availability Zone; null until enable_k3s=true."
  value       = var.enable_k3s ? { for az, node in aws_instance.k3s_worker : az => node.private_ip } : null
}

output "kubernetes_uploads_bucket" {
  description = "Bucket name to put in the Kubernetes application ConfigMap; credentials are never included."
  value       = aws_s3_bucket.uploads.bucket
  sensitive   = false
}

output "kubernetes_s3_configmap_yaml" {
  description = "Rendered non-secret ConfigMap manifest for Kubernetes; apply it before the base Deployment."
  value = templatefile("${path.root}/../../kubernetes/configmap.s3.yaml.tftpl", {
    uploads_bucket = aws_s3_bucket.uploads.bucket
  })
}

output "uploads_bucket_name" {
  description = "Terraform-managed private uploads bucket name."
  value       = aws_s3_bucket.uploads.bucket
}

output "application_secret_arn" {
  description = "Secrets Manager metadata ARN; secret value is never managed by Terraform."
  value       = aws_secretsmanager_secret.app.arn
}

output "database_secret_arn" {
  description = "Secrets Manager metadata ARN; secret value is never managed by Terraform."
  value       = aws_secretsmanager_secret.db.arn
}
