variable "project_name" {
  description = "Project resource name prefix"
  type        = string
  default     = "ci-akim-shakirov-7864"
}

variable "vpc_cidr" {
  description = "VPC CIDR block"
  type        = string
  default     = "10.126.0.0/16"
}

variable "availability_zones" {
  description = "Availability Zones"
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b"]
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "project"
}

variable "budget_alert_email" {
  description = "Optional address that must confirm the project budget SNS subscription."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.budget_alert_email == null || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.budget_alert_email))
    error_message = "budget_alert_email must be a valid email address or null."
  }
}

variable "enable_alb" {
  description = "Create the public ALB resources for a short R5 integration-test or demonstration window."
  type        = bool
  default     = false
}

variable "enable_nat_public_proxy" {
  description = "Expose the optional NAT-instance Nginx reverse proxy publicly. Leave false when the app uses an internet-facing ALB."
  type        = bool
  default     = false
}

variable "ingress_port" {
  description = "Port exposed by the Kubernetes ingress endpoint that receives ALB or NAT-instance Nginx traffic."
  type        = number
  default     = 8000

  validation {
    condition     = var.ingress_port >= 1 && var.ingress_port <= 65535
    error_message = "ingress_port must be a valid TCP port."
  }
}

variable "traefik_nodeport" {
  description = "Private Traefik NodePort used by the economical Nginx path."
  type        = number
  default     = 32080
  validation {
    condition     = var.traefik_nodeport >= 30000 && var.traefik_nodeport <= 32767
    error_message = "traefik_nodeport must be in the Kubernetes NodePort range."
  }
}

variable "nginx_upstream" {
  description = "Optional host:port of the reachable k3s Ingress/Traefik endpoint for Nginx on the NAT instance (for example, 10.126.11.10:8000). Empty keeps Nginx healthy and returns HTTP 503."
  type        = string
  default     = ""

  validation {
    condition     = var.nginx_upstream == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9.-]*:[0-9]{1,5}$", var.nginx_upstream))
    error_message = "nginx_upstream must be empty or a DNS name/IPv4 address followed by a port, for example 10.126.11.10:8000."
  }
}

variable "nginx_tls_enabled" {
  description = "Open TCP/443 on the NAT instance and enable its TLS server block only when certificate and key files are already provisioned on that instance."
  type        = bool
  default     = false
}

variable "nginx_tls_certificate_path" {
  description = "Existing PEM certificate path on the NAT instance, used only when nginx_tls_enabled is true."
  type        = string
  default     = "/etc/pki/nginx/server.crt"
}

variable "nginx_tls_certificate_key_path" {
  description = "Existing PEM private-key path on the NAT instance, used only when nginx_tls_enabled is true."
  type        = string
  default     = "/etc/pki/nginx/private/server.key"
}

variable "acm_certificate_arn" {
  description = "Optional issued ACM certificate ARN in eu-central-1. When supplied with enable_alb=true, Terraform creates both the ALB HTTPS listener and its TCP/443 ingress rule. No certificate is created by this configuration."
  type        = string
  default     = null
  nullable    = true
}

variable "enable_k3s" {
  description = "Create the economical k3s control-plane and worker EC2 instances. Kept false so a plan cannot create compute accidentally."
  type        = bool
  default     = false
}

variable "k3s_instance_type" {
  description = "ARM64 EC2 type for the k3s server and workers. t4g.small is the minimum recommended starting point for this design."
  type        = string
  default     = "t4g.small"
}

variable "k3s_token_parameter_name" {
  description = "Existing SecureString SSM parameter containing a randomly generated k3s join token. Terraform never creates or reads its value."
  type        = string
  default     = "/css4005/k3s/token"
}

variable "enable_m3_postgres" {
  description = "Create the M3 self-hosted PostgreSQL primary and standby in the existing DB subnets."
  type        = bool
  default     = false
}

variable "postgres_instance_type" {
  description = "ARM64 EC2 instance type for both PostgreSQL nodes."
  type        = string
  default     = "t4g.small"
}

variable "postgres_data_volume_gib" {
  description = "Encrypted gp3 PostgreSQL data volume size per node."
  type        = number
  default     = 30
}

variable "postgres_backup_retention_days" {
  description = "Local and S3 backup retention; rubric requires 14 days."
  type        = number
  default     = 14
}


