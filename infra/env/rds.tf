resource "aws_db_subnet_group" "main" {
  name       = local.name
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_instance" "main" {
  identifier     = local.name
  engine         = "mysql"
  engine_version = "8.4"
  instance_class = var.db_instance_class

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "orders"
  username = "orders"

  # Write-only: Terraform sends the password to RDS but never stores it in state or shows it in a plan.
  password_wo         = ephemeral.random_password.db.result
  password_wo_version = var.db_password_version

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  multi_az               = var.db_multi_az

  # Automated backups also turn on point-in-time restore (see RUNBOOK.md).
  backup_retention_period = var.backup_retention_days
  deletion_protection     = var.deletion_protection

  # Prod keeps a last snapshot if the database is ever destroyed. Staging data is disposable.
  skip_final_snapshot       = var.environment != "prod"
  final_snapshot_identifier = "${local.name}-final"
}

# --- Database password ---
# Generated during apply and never saved: "ephemeral" values exist only while Terraform runs.
# The database and the secret only take a new password when var.db_password_version changes. Both use
# the same number, so they always change together.
ephemeral "random_password" "db" {
  length  = 32
  special = false # letters and digits only, so no character needs escaping
}

# Where ECS reads the password from. No automatic rotation: a rotated password would break running
# tasks, which only read it when they start.
resource "aws_secretsmanager_secret" "db_password" {
  name = "${local.name}-db-password"
}

resource "aws_secretsmanager_secret_version" "db_password" {
  secret_id                = aws_secretsmanager_secret.db_password.id
  secret_string_wo         = ephemeral.random_password.db.result
  secret_string_wo_version = var.db_password_version
}
