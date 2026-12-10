resource "aws_ecs_cluster" "main" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

# --- orders-api ---

resource "aws_ecs_task_definition" "orders_api" {
  family                   = "${local.name}-orders-api"
  skip_destroy             = true # keep old revisions: a service may still run one, or roll back to it
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution["orders-api"].arn

  container_definitions = jsonencode([{
    name         = "orders-api"
    image        = "${local.ecr_registry}/eafoods/orders-api:${var.image_tag}"
    essential    = true
    portMappings = [{ containerPort = 8000 }]

    # gunicorn is told to use /dev/shm (see the Dockerfile), so nothing writes to the container's disk.
    readonlyRootFilesystem = true

    environment = [
      { name = "DB_HOST", value = aws_db_instance.main.address },
      { name = "DB_PORT", value = "3306" },
      { name = "DB_NAME", value = "orders" },
      { name = "DB_USER", value = "orders" },
    ]

    # ECS reads the secret at task start, so the value is never in the task definition or the image.
    secrets = [
      { name = "DB_PASSWORD", valueFrom = aws_secretsmanager_secret.db_password.arn },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.service["orders-api"].name
        awslogs-region        = var.region
        awslogs-stream-prefix = "ecs"
      }
    }
  }])
}

resource "aws_ecs_service" "orders_api" {
  name            = "orders-api"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.orders_api.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.orders_api.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.service["orders-api"].arn
    container_name   = "orders-api"
    container_port   = 8000
  }

  # The container runs migrations before gunicorn starts, so ignore failed health checks for the first minute.
  health_check_grace_period_seconds = 60

  # A deployment whose tasks never become healthy is stopped and rolled back automatically.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # The pipeline registers a new task definition revision on every deploy. Terraform owns everything else.
  lifecycle {
    ignore_changes = [task_definition]
  }

  # The target group must be attached to the load balancer before the service can use it.
  depends_on = [aws_lb_listener_rule.service]
}

# --- notify-svc ---

resource "aws_ecs_task_definition" "notify_svc" {
  family                   = "${local.name}-notify-svc"
  skip_destroy             = true # keep old revisions: a service may still run one, or roll back to it
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution["notify-svc"].arn

  container_definitions = jsonencode([{
    name         = "notify-svc"
    image        = "${local.ecr_registry}/eafoods/notify-svc:${var.image_tag}"
    essential    = true
    portMappings = [{ containerPort = 3000 }]

    # The service writes nothing to disk, so a break-in cannot change files in the container.
    readonlyRootFilesystem = true

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.service["notify-svc"].name
        awslogs-region        = var.region
        awslogs-stream-prefix = "ecs"
      }
    }
  }])
}

resource "aws_ecs_service" "notify_svc" {
  name            = "notify-svc"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.notify_svc.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.notify_svc.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.service["notify-svc"].arn
    container_name   = "notify-svc"
    container_port   = 3000
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  lifecycle {
    ignore_changes = [task_definition]
  }

  depends_on = [aws_lb_listener_rule.service]
}
