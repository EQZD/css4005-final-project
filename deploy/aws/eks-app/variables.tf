variable "aws_region" {
  type    = string
  default = "eu-central-1"
}

variable "aws_profile" {
  type    = string
  default = "terraform"
}

variable "cluster_name" {
  type    = string
  default = "ci-akim-eks"
}

variable "project_name" {
  type    = string
  default = "ci-akim-shakirov-7864"
}

variable "app_subnet_ids" {
  description = "Existing private application subnets in eu-central-1a and eu-central-1b."
  type        = list(string)
  default     = ["subnet-0937dee30b3c0ef74", "subnet-06839dd35e11afbd4"]
}

variable "app_security_group_id" {
  description = "Existing app SG; its DB egress is allowed by the existing DB SG."
  type        = string
  default     = "sg-0ac31288d60916328"
}

variable "ecr_repository_name" {
  type    = string
  default = "ci-akim-shakirov-7864/internship-offers"
}

variable "uploads_bucket_name" {
  description = "Existing M2 uploads bucket. No bucket is created by this stack."
  type        = string
  default     = "ci-akim-shakirov-7864-uploads-20261210134637422100000003"
}

variable "spot_instance_types" {
  description = "One-vCPU ARM64 choices to spread across the separate Spot quota."
  type        = list(string)
  default     = ["m7g.medium", "m6g.medium", "c7g.medium", "c6g.medium"]
}

variable "alb_name" {
  description = "Current EKS Auto Mode ALB name; override if the Ingress is recreated."
  type        = string
  default     = "k8s-internsh-internsh-69efbdb131"
}

variable "alb_target_group_name" {
  description = "Current EKS Auto Mode target group name; override if the Ingress is recreated."
  type        = string
  default     = "k8s-internsh-internsh-554641b550"
}

variable "alert_email" {
  description = "Optional email address for CloudWatch alarm notifications; the subscription must be confirmed."
  type        = string
  default     = null
  nullable    = true
}
