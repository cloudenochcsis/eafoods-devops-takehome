variable "region" {
  type    = string
  default = "eu-west-1"
}

variable "aws_account_id" {
  description = "A variable, not a data source, so plan works without real credentials."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository allowed to assume the plan role, as owner/repo, or owner@OWNER_ID/repo@REPO_ID for repositories created after July 15, 2026 (see README)."
  type        = string
}
