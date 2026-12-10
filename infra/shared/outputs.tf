output "state_bucket" {
  value = aws_s3_bucket.state.bucket
}

output "ecr_repository_urls" {
  value = { for name, repo in aws_ecr_repository.service : name => repo.repository_url }
}

output "github_plan_role_arn" {
  value = aws_iam_role.github_plan.arn
}
