# Placeholders: replace the account id, repo, domain and zone id with real values before applying.
environment     = "staging"
aws_account_id  = "123456789012"
azs             = ["eu-west-1a", "eu-west-1b"]
github_repo     = "example-org/eafoods"
domain_name     = "staging.example.com"
route53_zone_id = "Z0000000000EXAMPLE"

# Small and cheap: staging data is disposable.
desired_count         = 1
db_instance_class     = "db.t4g.micro"
db_multi_az           = false
backup_retention_days = 1
deletion_protection   = false
log_retention_days    = 7
db_password_version   = 1
