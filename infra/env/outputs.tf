output "url" {
  value = "https://${var.domain_name}"
}

output "alb_dns_name" {
  value = aws_lb.main.dns_name
}

output "ecs_cluster" {
  value = aws_ecs_cluster.main.name
}

output "db_endpoint" {
  value = aws_db_instance.main.address
}

output "db_secret_arn" {
  value = aws_secretsmanager_secret.db_password.arn
}

output "github_deploy_role_arn" {
  value = aws_iam_role.github_deploy.arn
}

output "alarms_topic_arn" {
  value = aws_sns_topic.alarms.arn
}

# Exact revisions Terraform registered. Used to put a Terraform change to a task definition live (see README).
output "orders_api_task_definition_arn" {
  value = aws_ecs_task_definition.orders_api.arn
}

output "notify_svc_task_definition_arn" {
  value = aws_ecs_task_definition.notify_svc.arn
}
