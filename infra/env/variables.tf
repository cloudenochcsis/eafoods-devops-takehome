variable "region" {
  type    = string
  default = "eu-west-1"
}

variable "environment" {
  type = string

  validation {
    condition     = contains(["staging", "prod"], var.environment)
    error_message = "environment must be staging or prod."
  }
}

variable "aws_account_id" {
  description = "A variable, not a data source, so plan works without real credentials."
  type        = string
}

variable "azs" {
  description = "The two availability zones to spread across."
  type        = list(string)
}

variable "github_repo" {
  description = "GitHub repository allowed to deploy, as owner/repo, or owner@OWNER_ID/repo@REPO_ID for repositories created after July 15, 2026 (see README)."
  type        = string
}

variable "domain_name" {
  description = "Public hostname of the load balancer."
  type        = string
}

variable "route53_zone_id" {
  description = "Hosted zone that contains domain_name."
  type        = string
}

variable "image_tag" {
  description = "Git SHA used for the first task definition. After that the pipeline registers new revisions."
  type        = string
  default     = "bootstrap"
}

variable "desired_count" {
  description = "Tasks per service."
  type        = number
}

variable "db_instance_class" {
  type = string
}

variable "db_multi_az" {
  type = bool
}

variable "backup_retention_days" {
  type = number
}

variable "deletion_protection" {
  type = bool
}

variable "log_retention_days" {
  type = number
}

variable "db_password_version" {
  description = "Raise by one to rotate the database password in this environment, then redeploy orders-api."
  type        = number
  default     = 1
}

variable "alarm_email" {
  description = "Optional address that receives alarm emails."
  type        = string
  default     = ""
}

locals {
  name = "eafoods-${var.environment}"

  # Only used where the two services are configured identically.
  services = {
    "orders-api" = { port = 8000, path = "/orders*", priority = 10 }
    "notify-svc" = { port = 3000, path = "/notify*", priority = 20 }
  }

  ecr_registry = "${var.aws_account_id}.dkr.ecr.${var.region}.amazonaws.com"
  ecr_arn      = "arn:aws:ecr:${var.region}:${var.aws_account_id}:repository/eafoods"
}
