data "aws_eks_cluster" "app" {
  name = var.cluster_name
}

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_secretsmanager_secret" "application" {
  name = "${var.project_name}/application"
}

resource "aws_secretsmanager_secret" "app_database_runtime" {
  name                    = "${var.project_name}/application-database-runtime"
  recovery_window_in_days = 7
  description             = "Only the app_rw credential consumed by the Internship Offers workload."

  tags = { Project = var.project_name }
}

resource "aws_secretsmanager_secret" "app_database_migration" {
  name                    = "${var.project_name}/application-database-migration"
  recovery_window_in_days = 7
  description             = "Admin credential and restricted app login for the one-shot schema migration Job."

  tags = { Project = var.project_name }
}

locals {
  cluster_security_group_id = data.aws_eks_cluster.app.vpc_config[0].cluster_security_group_id
  uploads_bucket_arn        = "arn:${data.aws_partition.current.partition}:s3:::${var.uploads_bucket_name}"
  node_policies = toset([
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEC2ContainerRegistryPullOnly",
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ])
}

resource "aws_ecr_repository" "app" {
  name                 = var.ecr_repository_name
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = {
    Project = var.project_name
    Role    = "application-container-registry"
  }
}

resource "aws_iam_role" "nodegroup" {
  name        = "${var.project_name}-eks-nodegroup"
  description = "EC2 role for the EKS application Spot managed node group."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = { Project = var.project_name }
}

resource "aws_iam_role_policy_attachment" "nodegroup" {
  for_each   = local.node_policies
  role       = aws_iam_role.nodegroup.name
  policy_arn = each.value
}

resource "aws_iam_role_policy_attachment" "nodegroup_cloudwatch" {
  role       = aws_iam_role.nodegroup.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_launch_template" "nodegroup" {
  name_prefix            = "${var.project_name}-eks-app-"
  update_default_version = true
  vpc_security_group_ids = [local.cluster_security_group_id, var.app_security_group_id]

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name    = "${var.project_name}-eks-app-spot"
      Project = var.project_name
      Role    = "eks-application-node"
    }
  }

  tags = {
    Project = var.project_name
    Role    = "eks-application-node-launch-template"
  }
}

resource "aws_eks_node_group" "app" {
  cluster_name    = data.aws_eks_cluster.app.name
  node_group_name = "${var.project_name}-app-spot"
  node_role_arn   = aws_iam_role.nodegroup.arn
  subnet_ids      = var.app_subnet_ids
  capacity_type   = "SPOT"
  instance_types  = var.spot_instance_types
  ami_type        = "AL2023_ARM_64_STANDARD"

  launch_template {
    id      = aws_launch_template.nodegroup.id
    version = tostring(aws_launch_template.nodegroup.latest_version)
  }

  scaling_config {
    min_size     = 2
    desired_size = 2
    max_size     = 2
  }

  labels = {
    workload = "internship-offers"
  }

  update_config {
    max_unavailable = 1
  }

  tags = {
    Project = var.project_name
    Role    = "eks-application-nodegroup"
  }

  depends_on = [aws_iam_role_policy_attachment.nodegroup]
}

resource "aws_eks_addon" "pod_identity_agent" {
  cluster_name = data.aws_eks_cluster.app.name
  addon_name   = "eks-pod-identity-agent"
}

# Auto Mode supplies these components to Auto Mode nodes. They are still
# required on the conventional managed node group in this mixed compute cluster.
resource "aws_eks_addon" "vpc_cni" {
  cluster_name  = data.aws_eks_cluster.app.name
  addon_name    = "vpc-cni"
  addon_version = "v1.22.4-eksbuild.14"
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name  = data.aws_eks_cluster.app.name
  addon_name    = "kube-proxy"
  addon_version = "v1.37.0-eksbuild.45"
}

resource "aws_eks_addon" "coredns" {
  cluster_name  = data.aws_eks_cluster.app.name
  addon_name    = "coredns"
  addon_version = "v1.14.7-eksbuild.35"
}

resource "aws_eks_addon" "cloudwatch_observability" {
  cluster_name = data.aws_eks_cluster.app.name
  addon_name   = "amazon-cloudwatch-observability"

  depends_on = [aws_iam_role_policy_attachment.nodegroup_cloudwatch]
}

resource "aws_iam_role" "app_s3" {
  name        = "${var.project_name}-eks-app-s3"
  description = "S3 access for Internship Offers pods in the internship-offers namespace."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowOnlyInternshipOffersPod"
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = {
          "aws:RequestTag/eks-cluster-name"           = var.cluster_name
          "aws:RequestTag/kubernetes-namespace"       = "internship-offers"
          "aws:RequestTag/kubernetes-service-account" = "internship-offers"
        }
      }
    }]
  })

  tags = { Project = var.project_name }
}

resource "aws_iam_role_policy" "app_s3" {
  name = "uploads-bucket-items-only"
  role = aws_iam_role.app_s3.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "BucketHealthCheck"
        Effect   = "Allow"
        Action   = ["s3:GetBucketLocation"]
        Resource = local.uploads_bucket_arn
      },
      {
        Sid       = "ListAttachmentPrefixOnly"
        Effect    = "Allow"
        Action    = ["s3:ListBucket"]
        Resource  = local.uploads_bucket_arn
        Condition = { StringLike = { "s3:prefix" = ["items", "items/*"] } }
      },
      {
        Sid      = "AttachmentObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${local.uploads_bucket_arn}/items/*"
      },
      {
        Sid    = "ReadApplicationRuntimeSecrets"
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          data.aws_secretsmanager_secret.application.arn,
          aws_secretsmanager_secret.app_database_runtime.arn,
        ]
      }
    ]
  })
}

resource "aws_eks_pod_identity_association" "app_s3" {
  cluster_name    = data.aws_eks_cluster.app.name
  namespace       = "internship-offers"
  service_account = "internship-offers"
  role_arn        = aws_iam_role.app_s3.arn

  depends_on = [aws_eks_addon.pod_identity_agent]
}

resource "aws_iam_role" "app_migration" {
  name        = "${var.project_name}-eks-app-migration"
  description = "Pod Identity role for one-shot application schema migrations."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = {
          "aws:RequestTag/eks-cluster-name"           = var.cluster_name
          "aws:RequestTag/kubernetes-namespace"       = "internship-offers"
          "aws:RequestTag/kubernetes-service-account" = "internship-offers-migrations"
        }
      }
    }]
  })

  tags = { Project = var.project_name }
}

resource "aws_iam_role_policy" "app_migration" {
  name = "read-only-schema-migration-secret"
  role = aws_iam_role.app_migration.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = aws_secretsmanager_secret.app_database_migration.arn
    }]
  })
}

resource "aws_eks_pod_identity_association" "app_migration" {
  cluster_name    = data.aws_eks_cluster.app.name
  namespace       = "internship-offers"
  service_account = "internship-offers-migrations"
  role_arn        = aws_iam_role.app_migration.arn

  depends_on = [aws_eks_addon.pod_identity_agent]
}

# GitHub Actions uses a short-lived OIDC session scoped to this repository's
# protected main branch. The EKS access policy is namespace-scoped to the app.
resource "aws_iam_openid_connect_provider" "github_actions" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]

  tags = { Project = var.project_name }
}

resource "aws_iam_role" "github_actions_deploy" {
  name        = "${var.project_name}-github-actions-deploy"
  description = "GitHub OIDC role for ECR publish and namespace-scoped EKS deployment."

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.github_actions.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:EQZD@68696155/css4005-final-project@1468520133:ref:refs/heads/main"
        }
      }
    }]
  })

  tags = { Project = var.project_name }
}

resource "aws_iam_role_policy" "github_actions_deploy" {
  name = "publish-image-and-describe-cluster"
  role = aws_iam_role.github_actions_deploy.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "PushOnlyProjectImage"
        Effect = "Allow"
        Action = [
          "ecr:BatchGetImage",
          "ecr:BatchCheckLayerAvailability",
          "ecr:CompleteLayerUpload",
          "ecr:DescribeImages",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart",
        ]
        Resource = aws_ecr_repository.app.arn
      },
      {
        Sid      = "DescribeOnlyProjectCluster"
        Effect   = "Allow"
        Action   = ["eks:DescribeCluster"]
        Resource = data.aws_eks_cluster.app.arn
      },
      {
        Sid      = "DescribeProjectClusterUpdates"
        Effect   = "Allow"
        Action   = ["eks:DescribeUpdate"]
        Resource = data.aws_eks_cluster.app.arn
      },
      {
        Sid      = "TemporarilyAllowGitHubRunnerToReachProjectCluster"
        Effect   = "Allow"
        Action   = ["eks:UpdateClusterConfig"]
        Resource = data.aws_eks_cluster.app.arn
        Condition = {
          Bool = {
            "eks:endpointPublicAccess"  = "true"
            "eks:endpointPrivateAccess" = "true"
          }
        }
      },
    ]
  })
}

resource "aws_eks_access_entry" "github_actions_deploy" {
  cluster_name  = data.aws_eks_cluster.app.name
  principal_arn = aws_iam_role.github_actions_deploy.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "github_actions_deploy" {
  cluster_name  = data.aws_eks_cluster.app.name
  principal_arn = aws_iam_role.github_actions_deploy.arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"

  access_scope {
    type       = "namespace"
    namespaces = ["internship-offers"]
  }

  depends_on = [aws_eks_access_entry.github_actions_deploy]
}
