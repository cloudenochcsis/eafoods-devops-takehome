# --- ECS execution roles: used by ECS itself to start a task, not by the app code ---
# There is no task role at all: neither app calls an AWS API, so the containers get no AWS permissions.

resource "aws_iam_role" "execution" {
  for_each = local.services

  name = "${local.name}-${each.key}-execution"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "execution" {
  for_each = local.services

  name = "pull-image-and-write-logs"
  role = aws_iam_role.execution[each.key].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Logging in to ECR. AWS does not allow this action to be limited to one repository.
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        # Pull the image, from this service's own repository only.
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:GetDownloadUrlForLayer", "ecr:BatchGetImage"]
        Resource = "${local.ecr_arn}/${each.key}"
      },
      {
        # Write container logs, to this service's own log group only.
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.service[each.key].arn}:*"
      },
    ]
  })
}

resource "aws_iam_role_policy" "orders_api_db_secret" {
  name = "read-db-password"
  role = aws_iam_role.execution["orders-api"].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      # Only orders-api may read the database password, and only that one secret.
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = aws_secretsmanager_secret.db_password.arn
    }]
  })
}

# --- Role the GitHub Actions deploy job assumes through OIDC ---

locals {
  # The GitHub environment is called "production", the Terraform environment "prod".
  github_environment = var.environment == "prod" ? "production" : "staging"
}

resource "aws_iam_role" "github_deploy" {
  name = "${local.name}-github-deploy"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com" }
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          # Only jobs running in this GitHub environment of this repo. For production that means after the manual approval.
          "token.actions.githubusercontent.com:sub" = "repo:${var.github_repo}:environment:${local.github_environment}"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "github_deploy" {
  name = "deploy"
  role = aws_iam_role.github_deploy.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Check that the image tag being deployed exists in ECR.
        Effect   = "Allow"
        Action   = "ecr:DescribeImages"
        Resource = ["${local.ecr_arn}/orders-api", "${local.ecr_arn}/notify-svc"]
      },
      {
        # Read the current task definition and register a new revision. These actions are not reliably
        # limited by resource, so the real limit is the PassRole statement below: a new revision can only
        # use this environment's two execution roles.
        Effect   = "Allow"
        Action   = ["ecs:DescribeTaskDefinition", "ecs:RegisterTaskDefinition"]
        Resource = "*"
      },
      {
        # Point the two services of this environment at the new revision and wait until they are stable.
        Effect   = "Allow"
        Action   = ["ecs:UpdateService", "ecs:DescribeServices"]
        Resource = [aws_ecs_service.orders_api.arn, aws_ecs_service.notify_svc.arn]
      },
      {
        # Registering a task definition hands the execution role to ECS. Limit that to our two roles.
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = [aws_iam_role.execution["orders-api"].arn, aws_iam_role.execution["notify-svc"].arn]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
    ]
  })
}

# Images are built once and pushed by the staging job. Production deploys the same image, so its role cannot push.
resource "aws_iam_role_policy" "github_push_images" {
  count = var.environment == "staging" ? 1 : 0

  name = "push-images"
  role = aws_iam_role.github_deploy.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Logging in to ECR. AWS does not allow this action to be limited to one repository.
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        # Upload image layers and tags to our two repositories.
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage",
        ]
        Resource = ["${local.ecr_arn}/orders-api", "${local.ecr_arn}/notify-svc"]
      },
    ]
  })
}
