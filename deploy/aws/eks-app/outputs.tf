output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "node_group_name" {
  value = aws_eks_node_group.app.node_group_name
}

output "app_s3_role_arn" {
  value = aws_iam_role.app_s3.arn
}

output "app_database_runtime_secret_arn" {
  value = aws_secretsmanager_secret.app_database_runtime.arn
}

output "app_database_migration_secret_arn" {
  value = aws_secretsmanager_secret.app_database_migration.arn
}

output "github_actions_deploy_role_arn" {
  value = aws_iam_role.github_actions_deploy.arn
}
