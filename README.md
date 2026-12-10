# EA Foods DevOps take-home

Two small services on AWS ECS Fargate, with Terraform, GitHub Actions and a runbook.

- `orders-api`: Django + gunicorn on port 8000. `GET /health`, `GET /orders` (reads from MySQL).
- `notify-svc`: Node.js built-in `http` on port 3000. `GET /health`, `GET /notify`. Logs one JSON line per request.

Nothing in this repository has been applied to an AWS account. The assignment asks for `terraform validate` and plan output only. The plan output is in `docs/terraform-plan-shared.txt`, `docs/terraform-plan-staging.txt` and `docs/terraform-plan-prod.txt`. It was generated with placeholder credentials and the placeholder values in the tfvars files. What that leaves unproven is listed under [Not tested](#not-tested).

Operations procedures (rollback, database restore, alarms) are in [RUNBOOK.md](RUNBOOK.md).

## Run locally

Needs Docker only.

```bash
docker compose up --build -d

curl localhost:8000/health   # {"status": "ok"}
curl localhost:8000/orders   # two seeded orders
curl localhost:3000/health
curl localhost:3000/notify

docker compose logs notify-svc   # one JSON line per request
docker compose down -v           # stop and delete the local database
```

The MySQL password in `docker-compose.yml` is for local use only. It is not used anywhere in AWS.

Lint and tests without Docker. `pip` compiles `mysqlclient`, which needs the MySQL client headers and `pkg-config` (macOS: `brew install mysql-client pkg-config`, Ubuntu: `apt-get install build-essential pkg-config default-libmysqlclient-dev`).

```bash
cd apps/orders-api
pip install -r requirements-dev.txt
ruff check .
python manage.py test        # uses SQLite when DB_HOST is not set

cd ../notify-svc
npm ci
npm run lint
npm test
```

## Repository layout

```
apps/orders-api/      Django project, tests, Dockerfile
apps/notify-svc/      server.js, test, Dockerfile
docker-compose.yml    both services plus MySQL for local use
infra/shared/         applied once per AWS account: state bucket, ECR repos, GitHub OIDC provider, plan role
infra/env/            applied once per environment with staging.tfvars or prod.tfvars
.github/workflows/    ci.yml, deploy.yml, deploy-env.yml, rollback.yml
docs/                 terraform plan output for shared, staging and prod
RUNBOOK.md            rollback, point-in-time restore, alarms
```

## Architecture

```mermaid
flowchart TB
  user([Internet])
  gha[GitHub Actions]

  subgraph vpc[VPC, two availability zones]
    subgraph public[Public subnets]
      alb[ALB, HTTPS with ACM certificate]
      nat[NAT gateway, in the first AZ only]
    end
    subgraph private[Private subnets]
      orders[orders-api on Fargate, port 8000]
      notify[notify-svc on Fargate, port 3000]
      rds[(RDS MySQL)]
    end
  end

  subgraph aws[AWS services outside the VPC]
    ecs[ECS service API]
    ecr[(ECR images)]
    sm[Secrets Manager, DB password]
    cw[CloudWatch logs and alarms]
    sns[SNS alarm topic]
  end

  user -->|"HTTPS 443 (80 redirects)"| alb
  alb -->|"/orders*"| orders
  alb -->|"/notify*"| notify
  orders -->|3306| rds
  orders -->|443| nat
  notify -->|443| nat
  nat -->|pull images| ecr
  nat -->|write logs| cw
  nat -->|"read password at task start (orders-api only)"| sm
  cw -->|alarm| sns
  gha -->|"push images (role via OIDC and STS)"| ecr
  gha -->|"new task definition (role via OIDC and STS)"| ecs
  ecs -.->|rolls tasks| orders
  ecs -.->|rolls tasks| notify
```

How a request flows:

1. The ALB listens on 443 with an ACM certificate. Port 80 only redirects to 443.
2. `/orders*` goes to orders-api and `/notify*` goes to notify-svc. Any other path gets a fixed 404 from the ALB. That includes `/health`, which is only used by the target group health checks inside the VPC.
3. Tasks run in private subnets with no public IP. They reach ECR, CloudWatch Logs and Secrets Manager through the NAT gateway.
4. Only orders-api can reach the database. notify-svc has its own security group with no rule to RDS.
5. ECS reads the database password from Secrets Manager when a task starts and passes it to the container as `DB_PASSWORD`.

## Deploy

### One-time setup

You need an AWS account, a Route 53 hosted zone for the domain, and this repository on GitHub.

1. Replace the placeholders in `infra/env/staging.tfvars` and `infra/env/prod.tfvars` and commit them: account id (`123456789012`), GitHub repository (`example-org/eafoods`), domain names (`staging.example.com`, `app.example.com`) and the Route 53 zone id. The pull request plan reads these files, so it shows false differences until they hold the real values.

   GitHub repository format: repositories created after July 15, 2026 identify themselves to AWS with ids in the name, so set `github_repo` to `owner@OWNER_ID/repo@REPO_ID` (ids from `gh api repos/OWNER/REPO --jq '"\(.owner.id) \(.id)"'`). Older repositories use plain `owner/repo`. If the value is wrong, every AWS job fails at "Could not assume role".

   The commands below use two shell variables. Set them to your own values:

   ```bash
   ACCOUNT_ID=123456789012
   REPO=example-org/eafoods
   ```

2. Apply the shared stack once. It creates the state bucket, the two ECR repositories, the GitHub OIDC provider and the read-only plan role.

   This stack creates the bucket that holds Terraform state, so its first apply has to run with local state. Comment out the `backend "s3"` block in `infra/shared/main.tf`, then:

   ```bash
   cd infra/shared
   terraform init
   terraform apply -var aws_account_id=$ACCOUNT_ID -var github_repo=$REPO
   ```

   Now the bucket exists. Uncomment the `backend "s3"` block and move the state into the bucket. Terraform asks to confirm the copy.

   ```bash
   terraform init -migrate-state \
     -backend-config="bucket=eafoods-tfstate-$ACCOUNT_ID" \
     -backend-config="key=shared/terraform.tfstate" \
     -backend-config="region=eu-west-1"
   ```

3. In the GitHub repository settings:
   - Add repository variables `AWS_ACCOUNT_ID` and `AWS_REGION` (`eu-west-1`). All AWS jobs are skipped while `AWS_ACCOUNT_ID` is empty.
   - Create environments `staging` and `production`. Add required reviewers to `production`. That is the manual approval. On both environments set "Deployment branches" to `main` only, so a workflow on another branch cannot assume the deploy roles. Set a variable `APP_DOMAIN` on each GitHub environment (the same value as `domain_name` in its tfvars file); the deploy workflow requests `/orders` and `/notify` on it after every deploy and fails if they do not answer. To receive alarm emails, set `alarm_email` in the tfvars files and click the confirmation link AWS sends to that address; without both, the SNS topic delivers nothing.

4. Apply the environment stack once per environment. The same code is used for both. Only the var file and the state key change.

   ```bash
   cd ../env

   terraform init \
     -backend-config="bucket=eafoods-tfstate-$ACCOUNT_ID" \
     -backend-config="key=staging/terraform.tfstate" \
     -backend-config="region=eu-west-1"
   terraform apply -var-file=staging.tfvars -var desired_count=0

   terraform init -reconfigure \
     -backend-config="bucket=eafoods-tfstate-$ACCOUNT_ID" \
     -backend-config="key=prod/terraform.tfstate" \
     -backend-config="region=eu-west-1"
   terraform apply -var-file=prod.tfvars -var desired_count=0
   ```

   The first apply uses `-var desired_count=0` on purpose. No image exists in ECR yet (the first task definition points at a placeholder tag, `bootstrap`), so starting tasks now would only produce failed pulls. Then, in this order: merge to `main`, which pushes the images and deploys them to staging (if that merge changed nothing under `apps/`, start the Deploy workflow by hand from the Actions tab). Terraform is now pointed at the prod state, so run the staging `terraform init -reconfigure` from above again first. Then run the staging apply again without `-var desired_count=0` and check `https://<staging domain>/orders` answers. Only then approve the production deploy, switch back to the prod state with its `terraform init -reconfigure`, and run the prod apply again without `-var desired_count=0`. With zero tasks a deploy "succeeds" without starting anything, so do not approve production before staging has served a request. Until then the "no healthy targets" alarms are in ALARM, which is correct: nothing is serving yet.

Note the naming: Terraform calls the environment `prod`. The GitHub environment is called `production`.

### Every change after that

1. Open a pull request. `ci.yml` runs lint, tests, a vulnerability and secret scan, image builds, `terraform validate` and `terraform plan` for both environments.
2. Merge to `main`. `deploy.yml` builds both images, tags them with the full git SHA and pushes them to ECR. Then it deploys that SHA to staging.
3. When staging is stable, the production job waits for a reviewer to approve in the GitHub UI. After approval the same images are deployed to production. Nothing is rebuilt between staging and production.

Infrastructure changes are applied by hand with `terraform apply`. The pipeline plans but never applies. See trade-offs.

## CI/CD and rollback

| Workflow | Trigger | What it does |
|---|---|---|
| `ci.yml` | pull request | ruff + Django tests, eslint + node tests, Trivy scan (critical and high), build both images (no push), terraform fmt and validate, terraform plan for staging and prod |
| `deploy.yml` | push to `main` | build and push images, deploy to staging, wait for approval, deploy to production |
| `deploy-env.yml` | called by `deploy.yml` and `rollback.yml` | check the image tag exists in ECR, then for each service: fetch the task definition the service is running now, swap the image, deploy, wait until the service is stable. After each service, check the new revision is the one running, because the circuit breaker may have rolled it back |
| `rollback.yml` | manual | calls `deploy-env.yml` with an environment and an older git SHA |

GitHub authenticates to AWS with OIDC. There are no AWS keys in GitHub and no secrets in the workflows.

Rollback is a deploy of an older image tag. It uses the same workflow as a normal deploy, so the rollback path is exercised on every release. ECR keeps the last 200 images per repository and tags are immutable, so a SHA always points to the same image. The limit is shared by staging and prod, so prod must not fall more than 200 app releases behind or its image is expired. Only changes under `apps/` or to the deploy workflows build images. Steps are in [RUNBOOK.md](RUNBOOK.md#1-roll-back-a-bad-release).

ECS also has the deployment circuit breaker turned on with rollback. If the new tasks never become healthy, ECS returns to the previous task definition without anyone acting. It needs a previous successful deployment to return to, so it cannot help on the very first deploy.

## Security

Security groups. Each rule exists for one reason:

| Security group | Inbound | Outbound |
|---|---|---|
| `alb` | 443 and 80 from the internet (80 only redirects) | 8000 to `orders-api`, 3000 to `notify-svc` |
| `orders-api` | 8000 from `alb` | 3306 to `rds`; 443 to anywhere (image pull, logs, secret, through NAT) |
| `notify-svc` | 3000 from `alb` | 443 to anywhere |
| `rds` | 3306 from `orders-api` | none |

IAM roles:

| Role | Who uses it | What it may do |
|---|---|---|
| orders-api execution role | ECS, when starting the task | pull from `eafoods/orders-api`, write to its own log group, read the one database secret |
| notify-svc execution role | ECS, when starting the task | pull from `eafoods/notify-svc`, write to its own log group |
| `eafoods-<environment>-github-deploy` | deploy and rollback workflows, only from the matching GitHub environment | check an image tag exists, register task definitions (not limited by family: staging and prod share one account, so separate accounts would be the real isolation), update its own two services, pass the two execution roles to ECS. Only the staging role may push images |
| `eafoods-github-plan` | pull request plans | AWS managed `ReadOnlyAccess`, plus the lock objects of the staging and prod states. It cannot read secret values: refreshing the write-only password secret only lists its version ids |

Other points:

- There is no task role. The application code calls no AWS APIs, so the containers get no AWS permissions at all.
- The database password is generated by Terraform during apply as an ephemeral value and passed through write-only arguments to RDS and to a Secrets Manager secret. It is never in Terraform variables, Terraform state, plan output, the repository or the pipeline. It is not rotated automatically; rotating is a one-line change (`db_password_version` in that environment's tfvars file) followed by a redeploy of orders-api.
- RDS is in private subnets, not publicly accessible, and encrypted at rest.
- Containers run as a non-root user with a read-only root filesystem. Images are scanned on push to ECR.
- The production deploy role trusts only the `production` GitHub environment, so a job cannot use it without passing the approval.

## Monitoring

- Logs: each service writes to its own CloudWatch log group, `/ecs/eafoods-<environment>/orders-api` and `/ecs/eafoods-<environment>/notify-svc`. Retention is 7 days in staging and 30 days in prod.
- Alarms, per service, sent to the SNS topic `eafoods-<environment>-alarms`:
  - 5xx rate above 5% (target 5xx responses divided by request count). A rate, so it scales with traffic, and it must hold for 5 minutes in a row, so one failed request does not page anyone.
  - ECS service CPU above 80%.
  - Unhealthy target count above 0.
  - No healthy target for 3 minutes. Missing data counts as a breach, so a service with zero registered tasks also alarms.
- One more alarm per environment: any 5xx generated by the ALB itself (502, 503, 504), which the per-service rate does not count.
- Container Insights is on for the cluster.

What each alarm means and what to check first is in [RUNBOOK.md](RUNBOOK.md#3-alarms).

## Backups

RDS automated backups are on in both environments. They give point-in-time restore to any second inside the retention period.

- Prod: 7 days. A bad change made on Friday evening may not be noticed until Monday or Tuesday. Seven days covers a long weekend plus that detection lag. Backup storage up to the size of the database is free, so the cost is low. If there were a compliance requirement to keep data longer, I would raise retention (the maximum is 35 days) or add AWS Backup with monthly copies, not rely on this setting.
- Staging: 1 day. The data is disposable. I keep one day rather than zero because zero turns off point-in-time restore, and I want to be able to rehearse the restore runbook in staging.

Prod also has Multi-AZ, deletion protection and a final snapshot on destroy.

## Trade-offs

These are the choices I made to keep the design small, and what each one costs.

- One NAT gateway. It is a single point of failure for outbound traffic. If its availability zone fails, running tasks keep serving but new tasks cannot pull images or read the secret. One per AZ doubles the cost.
- Migrations run when the orders-api container starts. Simple, but with two tasks starting at once both run `migrate`, and a slow migration delays startup past the 60 second health check grace period. Fine for one small table. Not fine for a large schema: MySQL schema changes are not transactional, so two tasks migrating at once can collide.
- Terraform apply is manual. CI only plans. Infrastructure changes depend on someone running apply from a laptop with admin rights, and there is no record of it in the pipeline.
- The pipeline and Terraform both touch the task definition. The pipeline registers a new revision on every deploy, and the ECS services ignore task definition changes in Terraform. A deploy starts from the revision the service is running, so a rollback can never pick up a half-finished change. The cost: after changing CPU, memory or environment variables in Terraform, the new revision must be put live by hand. Apply with `-var image_tag=<the SHA running now>` so the new revision points at a real image, then point the service at that exact revision: `aws ecs update-service --cluster eafoods-<environment> --service orders-api --task-definition $(terraform output -raw orders_api_task_definition_arn)` (and the same with `notify_svc_task_definition_arn`). Until then deploys keep building on the old settings. A known wart: later plans without `-var image_tag` show the task definitions changing back to the `bootstrap` tag. That is noise, because no service ever uses that revision, but the cleaner design is to let one tool own the task definition.
- `ReadOnlyAccess` on the plan role is broad. It can read most things in the account, and it can be assumed by any pull request in the repository. It is simple and cannot change infrastructure (its only write access is the Terraform lock files in the state bucket), but a scoped read policy would be tighter.
- `ALLOWED_HOSTS` is `"*"` in Django. ALB health checks send the task IP as the Host header, and the task is only reachable from the ALB security group. Nothing in the app builds URLs from the Host header today.
- No Django `SECRET_KEY` is set, so each process generates a random one. That is safe only while nothing is signed (no sessions, no admin).
- The 5xx rate alarm counts only errors returned by the application. Errors generated by the ALB have their own alarm, which fires on any such error for 3 minutes and may be noisy during deploys.
- Both environments are in one AWS account and share the ECR repositories. Sharing ECR is deliberate, so the image tested in staging is the image promoted. One account means weaker isolation between staging and prod.
- The staging deploy role pushes images, so production always depends on staging having run first.
- orders-api connects as the RDS master user, and the password is not rotated automatically. I first used the RDS-managed secret, which rotates every 7 days, but tasks read the password only when they start, so every rotation would have broken `/orders` until a redeploy. A password that changes only when I change it, together with a redeploy, is the safer trade. The proper fix is a separate database user for the app with limited rights.
- Terraform generates one ephemeral password and writes it to both the database and the secret in the same apply. If an apply fails after one of the two was written, they can differ. The fix is to raise `db_password_version` for that environment and apply again, which writes a new password to both.
- Deploys to one environment are queued with a GitHub `concurrency` group. GitHub keeps only one waiting job per group, so if a second merge arrives while a production deploy waits for approval, the older waiting deploy can be cancelled. Approve the newest one.
- Images are about 286 MB (orders-api) and 239 MB (notify-svc) unpacked on my machine. Most of that is the base image. Distroless or Alpine Python would be smaller but harder to debug.
- There is no way to query the database by hand. No bastion and no ECS Exec. That is good for security and awkward during a restore. See the runbook.
- No WAF, no autoscaling, no VPC endpoints, no tracing. See the next section.

## Not tested

Nothing was applied, so these are checked by `terraform validate` and `terraform plan` only:

- Whether every name fits the AWS length limits and MySQL `8.4` is offered for both instance classes in the region.
- ACM validation and the DNS records. They need a real hosted zone.
- The deploy and rollback workflows against a real ECS service, and the IAM policies of the deploy roles. Only `actionlint` has checked the workflows.
- orders-api with a read-only root filesystem on Fargate. It works locally with `docker run --read-only`. If a task fails to start for that reason, remove `readonlyRootFilesystem` from `infra/env/ecs.tf`.
- The point-in-time restore procedure in the runbook.

How the saved plans were made: I copied `infra/env` and `infra/shared` to a scratch folder and added an override file there with a local backend and a provider block with placeholder keys and `skip_credentials_validation`, `skip_requesting_account_id` and `skip_metadata_api_check`. Then `terraform plan -var-file=<env>.tfvars -var image_tag=<40 character placeholder>`. The override file is not in the repository.

The first thing I would do with an AWS account is apply staging, merge once, run the Rollback workflow and rehearse the restore.

## What I would add for production

- A NAT gateway per AZ, or VPC endpoints for ECR, CloudWatch Logs, Secrets Manager and S3 so tasks do not need the internet at all.
- ECS service autoscaling on CPU or request count per target.
- AWS WAF on the ALB with the managed rule groups and a rate limit.
- Terraform apply in the pipeline, behind the same approval as a production deploy, with the plan saved as an artifact.
- Migrations as a one-off ECS task that runs before the service is updated.
- Separate AWS accounts for staging and production.
- A scoped policy on the plan role in place of `ReadOnlyAccess`.
- ALB access logs to S3 and VPC flow logs.
- Tracing (OpenTelemetry to X-Ray) and a CloudWatch dashboard. Alarms on RDS: free storage, CPU, connections.
- An alarm on response time.
- Alarms routed to a paging tool, not only an SNS email.
- Blue/green deployments with CodeDeploy if a rolling update is not safe enough.
- A separate database user for orders-api in place of the master user.
- A real Django `SECRET_KEY` from Secrets Manager and a fixed `ALLOWED_HOSTS` once the app uses sessions.
- AWS Backup with cross-region copies if the recovery requirements ask for it.
- A restore rehearsal on a schedule. A backup that has never been restored is not proven.

## Estimated monthly AWS cost

These are estimates. Prices are approximate eu-west-1 on-demand prices in USD as I know them, before tax, with no free tier, savings plan or reserved instance. I have not run this in an account. Check the AWS Pricing Calculator before relying on any number. A month is 730 hours.

Assumptions: low traffic, 20 GB gp3 database storage, 256 CPU / 512 MB tasks, staging runs 1 task per service and prod runs 2.

One Fargate task: 0.25 vCPU x $0.04048 + 0.5 GB x $0.004445 = $0.01234 per hour, x 730 = about $9.01 per month.

| Item | Staging | Prod |
|---|---|---|
| Fargate tasks | 2 tasks x $9.01 = $18.02 | 4 tasks x $9.01 = $36.04 |
| ALB, fixed | $0.0252 x 730 = $18.40 | $18.40 |
| ALB, usage | 1 LCU x $0.008 x 730 = $5.84 | $5.84 |
| NAT gateway, fixed | $0.048 x 730 = $35.04 | $35.04 |
| NAT gateway, data | 5 GB x $0.048 = $0.24 | 20 GB x $0.048 = $0.96 |
| Public IPv4 addresses | 3 (2 ALB, 1 NAT) x $0.005 x 730 = $10.95 | $10.95 |
| RDS instance | db.t4g.micro, single AZ: about $0.017 x 730 = $12.41 | db.t4g.small, Multi-AZ: about $0.068 x 730 = $49.64 |
| RDS storage | 20 GB x $0.127 = $2.54 | 20 GB x $0.254 (Multi-AZ) = $5.08 |
| RDS backup storage | $0 (free up to database size) | $0 |
| CloudWatch logs | 1 GB x $0.57 = $0.57 | 5 GB x $0.57 = $2.85 |
| CloudWatch alarms | 9 alarms, 11 metrics x $0.10 = $1.10 | $1.10 |
| CloudWatch Container Insights | about $10, rough | about $10, rough |
| Secrets Manager | 1 secret x $0.40 = $0.40 | $0.40 |
| Total | about $116 | about $176 |

Shared by both environments: ECR storage, about 5 GB x $0.10 = $0.50, and the S3 state bucket, a few cents. ACM certificates are free. I assume the Route 53 hosted zone already exists ($0.50 per month if not).

Both environments together come to about $292 per month.

Where I am least sure: the RDS hourly prices, the Container Insights line (it depends on how many metrics the cluster emits), and the ALB usage line, where 1 LCU is an upper allowance for very low traffic. Data transfer out to the internet is not included. At this traffic it is small.

Main cost drivers:

- The NAT gateway is the largest fixed line in staging, about $35 plus its public IP. It costs more than the two tasks it serves.
- The ALB is about $18 per environment before any traffic, about $24 with the usage allowance.
- RDS Multi-AZ doubles the instance and storage price. It is the main reason prod costs more than staging.

The cheapest saving would be to shut staging down outside working hours, or to share one ALB and one NAT gateway between environments. I did not do either because the assignment asks for separate environments.
