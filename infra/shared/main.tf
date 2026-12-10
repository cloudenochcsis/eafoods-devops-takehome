# Applied once per account: everything staging and prod share.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bucket and key are passed at init: -backend-config="bucket=..." -backend-config="key=shared/terraform.tfstate"
  backend "s3" {
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "eafoods"
      Environment = "shared"
      ManagedBy   = "terraform"
    }
  }
}

# --- Terraform state bucket ---

resource "aws_s3_bucket" "state" {
  bucket = "eafoods-tfstate-${var.aws_account_id}"
}

# Versioning lets us recover an older state file after a bad apply.
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# --- ECR: one repo per service, shared by both environments so the same image is promoted ---

resource "aws_ecr_repository" "service" {
  for_each = toset(["orders-api", "notify-svc"])

  name = "eafoods/${each.key}"

  # Immutable tags: a git SHA always points at the same image, so a rollback is exact.
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

# Keep the last 200 images. Staging and prod share the repositories, so the limit must be far more
# than prod can fall behind, or the image prod is running could be expired.
resource "aws_ecr_lifecycle_policy" "service" {
  for_each   = aws_ecr_repository.service
  repository = each.value.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 200 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 200
      }
      action = { type = "expire" }
    }]
  })
}

# --- GitHub Actions logs in through OIDC, so no AWS keys are stored in GitHub ---

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

# Role used by "terraform plan" on pull requests. It can read but not change infrastructure.
resource "aws_iam_role" "github_plan" {
  name = "eafoods-github-plan"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          # Only pull request runs of this one repository may assume the role.
          "token.actions.githubusercontent.com:sub" = "repo:${var.github_repo}:pull_request"
        }
      }
    }]
  })
}

# Plan has to read every resource to compare it with the code.
resource "aws_iam_role_policy_attachment" "github_plan_read_only" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Plan refreshes the database password secret, and ReadOnlyAccess does not include reading secret values.
# Trade-off: a pull request run can read the database password. The database is only reachable from inside the VPC.
resource "aws_iam_role_policy" "github_plan_read_db_secret" {
  name = "read-db-secret"
  role = aws_iam_role.github_plan.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = "arn:aws:secretsmanager:${var.region}:${var.aws_account_id}:secret:eafoods-*-db-password-*"
    }]
  })
}

resource "aws_iam_role_policy" "github_plan_state_lock" {
  name = "state-lock"
  role = aws_iam_role.github_plan.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      # Plan takes the state lock, which means writing and deleting the .tflock object.
      # Only the two environment states that pull requests plan, not the shared one.
      Effect = "Allow"
      Action = ["s3:PutObject", "s3:DeleteObject"]
      Resource = [
        "${aws_s3_bucket.state.arn}/staging/terraform.tfstate.tflock",
        "${aws_s3_bucket.state.arn}/prod/terraform.tfstate.tflock",
      ]
    }]
  })
}
