# Placeholders: replace the account id, repo, domain and zone id with real values before applying.
environment     = "prod"
aws_account_id  = "123456789012"
azs             = ["eu-west-1a", "eu-west-1b"]
github_repo     = "example-org/eafoods"
domain_name     = "app.example.com"
route53_zone_id = "Z0000000000EXAMPLE"

# Two tasks and Multi-AZ so losing one availability zone does not take the service down.
desired_count         = 2
db_instance_class     = "db.t4g.small"
db_multi_az           = true
backup_retention_days = 7
deletion_protection   = true
log_retention_days    = 30
db_password_version   = 1
