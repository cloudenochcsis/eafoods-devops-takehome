# Runbook

Three procedures: roll back a bad release, restore the database to a point in time, and respond to an alarm.

The examples use production. For staging, set `ENV=staging`, use the staging domain, and pick the GitHub environment `staging`. The AWS and Terraform commands below read `$ENV`. The example URLs (`app.example.com`), the `environment=production` workflow input and `prod.tfvars` in the scaling note are production examples: swap them for staging too.

```bash
export AWS_REGION=eu-west-1
ENV=prod
CLUSTER=eafoods-$ENV
```

Values in `<angle brackets>` are for you to fill in.

Names to remember: Terraform and AWS resources say `prod`. The GitHub environment says `production`.

## 1. Roll back a bad release

A release is a pair of images tagged with a git SHA. Rolling back means deploying an older SHA. The Rollback workflow uses the same deploy steps as a normal release.

ECS may already have done it for you. The deployment circuit breaker is on with rollback, so a release whose tasks never become healthy is reverted automatically. This procedure is for a release that starts fine and then misbehaves.

### Find the last good SHA

Any of these:

- GitHub, Actions, Deploy workflow: the last run that succeeded for this environment before the bad one. Its commit SHA is the image tag.
- `git log --oneline main` and pick the commit before the bad merge. Use the full SHA (`git rev-parse <short sha>`). Only the head commit of each push to `main` has an image; the workflow checks the tag exists before it touches ECS.
- Ask ECS what ran before:

  ```bash
  # what is running now
  aws ecs describe-services --cluster $CLUSTER --services orders-api notify-svc \
    --query 'services[].taskDefinition'

  # recent revisions, newest first (the list includes revisions from failed deploys, so check the SHA was a good release)
  aws ecs list-task-definitions --family-prefix eafoods-$ENV-orders-api --sort DESC --max-items 5

  # the image (and so the SHA) of one revision
  aws ecs describe-task-definition --task-definition eafoods-$ENV-orders-api:<revision> \
    --query 'taskDefinition.containerDefinitions[0].image'
  ```

### Run the Rollback workflow

GitHub, Actions, Rollback, Run workflow. Choose the environment and paste the SHA. Or:

```bash
gh workflow run rollback.yml -f environment=production -f image_tag=<last good sha>
```

A production rollback waits for the same reviewer approval as a production deploy. Approve it in the run page.

The workflow checks that the tag exists in ECR, deploys it to both services and waits until they are stable. ECR keeps the last 200 images per repository, so the target has to be one of those.

### CLI fallback

Use this if GitHub Actions is unavailable. It points the service at a previous task definition revision, which already contains the old image.

```bash
aws ecs update-service --cluster $CLUSTER --service orders-api \
  --task-definition eafoods-$ENV-orders-api:<previous revision>

aws ecs update-service --cluster $CLUSTER --service notify-svc \
  --task-definition eafoods-$ENV-notify-svc:<previous revision>
```

This needs your own AWS credentials with permission to update the services.

### Verify

```bash
aws ecs wait services-stable --cluster $CLUSTER --services orders-api notify-svc

aws ecs describe-services --cluster $CLUSTER --services orders-api notify-svc \
  --query 'services[].{name:serviceName,taskDef:taskDefinition,running:runningCount,rollout:deployments[0].rolloutState}'

curl -i https://app.example.com/orders
curl -i https://app.example.com/notify
```

Expect `taskDef` to be the revision you rolled back to for both services (if it is not, the circuit breaker reversed your change), `rollout` to be `COMPLETED`, the running count to match the desired count, and both URLs to return 200. Then check that the 5xx and unhealthy target alarms return to OK.

### Afterwards

- Revert the bad commit on `main`. Otherwise the next merge deploys the bad code again.
- Rolling back the image does not undo database migrations. orders-api runs migrations on start, so a migration from the bad release stays applied. Migrations must stay compatible with the previous release. If a migration damaged data, use section 2.

## 2. Point-in-time database restore

RDS cannot restore over an existing instance. A restore always creates a new instance. The procedure is: restore to a new instance, swap names so the new one takes the old endpoint, then let Terraform adopt it.

Everything written after the restore time is lost. `/orders` is unavailable from the name swap until the service is redeployed, about 10 to 15 minutes. `/health` does not touch the database, so tasks stay healthy during that time.

Retention is 7 days in prod and 1 day in staging. You cannot restore further back than that.

### Step 1. Pick the time and check it is available

```bash
aws rds describe-db-instances \
  --query 'DBInstances[].{id:DBInstanceIdentifier,created:InstanceCreateTime,latest:LatestRestorableTime,subnets:DBSubnetGroup.DBSubnetGroupName,sg:VpcSecurityGroups[0].VpcSecurityGroupId}'
```

The earliest and latest time you can restore to:

```bash
aws rds describe-db-instance-automated-backups --db-instance-identifier eafoods-$ENV \
  --query 'DBInstanceAutomatedBackups[].RestoreWindow'
```

Set the values from that output. The restore time is UTC and should be just before the damage happened.

```bash
DB=<id from the output>
SUBNET_GROUP=<subnets from the output>
SG=<sg from the output>
RESTORE_TIME=2026-01-15T09:30:00Z
```

### Step 2. Restore to a new instance

Same subnet group and security group as the original, so it is private and only orders-api can reach it.

```bash
aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier $DB \
  --target-db-instance-identifier $DB-restore \
  --restore-time $RESTORE_TIME \
  --db-subnet-group-name $SUBNET_GROUP \
  --vpc-security-group-ids $SG \
  --no-publicly-accessible
  # for prod also add: --multi-az --deletion-protection

aws rds wait db-instance-available --db-instance-identifier $DB-restore
```

This takes 10 to 30 minutes for a small database. The original instance is untouched, so you can stop here with no impact.

### Step 3. Check the restored instance

```bash
aws rds describe-db-instances --db-instance-identifier $DB-restore \
  --query 'DBInstances[0].{status:DBInstanceStatus,endpoint:Endpoint.Address,public:PubliclyAccessible,encrypted:StorageEncrypted}'
```

Expect `available`, not public, encrypted.

Limit of this design: there is no bastion and no ECS Exec, so I cannot run SQL against the restored copy before the swap. The data check happens in step 6 through `/orders`. The old instance is kept until that check passes, so the swap can be reversed.

### Step 4. Swap the names

If the bad release added a database migration, roll orders-api back to the last good image first (section 1). The container runs migrations when it starts, so any task that restarts on the bad image after the swap would apply that migration to the restored data.

The endpoint hostname comes from the instance identifier. After the swap the restored instance answers on the hostname the tasks already use.

```bash
aws rds modify-db-instance --db-instance-identifier $DB \
  --new-db-instance-identifier $DB-old --apply-immediately
sleep 120  # the rename is asynchronous; the wait fails if the new name does not exist yet
aws rds wait db-instance-available --db-instance-identifier $DB-old

aws rds modify-db-instance --db-instance-identifier $DB-restore \
  --new-db-instance-identifier $DB --apply-immediately
sleep 120
aws rds wait db-instance-available --db-instance-identifier $DB
```

If a `wait` fails with `DBInstanceNotFound`, the rename has not finished. Run it again after a minute.

### Step 5. Let Terraform adopt the new instance

Terraform still tracks the old instance. Point it at the new one. Initialise `infra/env` for this environment first (see README, Deploy).

```bash
cd infra/env
terraform state rm aws_db_instance.main
terraform import -var-file=$ENV.tfvars aws_db_instance.main $DB
```

A restored instance keeps the master user and password it had at the restore time. If the password was not rotated between the restore time and now, that is still the password in the secret and orders-api keeps working at this point. If it was rotated, `/orders` fails until the apply and restart below.

Terraform cannot know that. The imported instance has no password version recorded, so the next apply sets a new password on the database. Make the secret change in the same apply: raise `db_password_version` by one in `$ENV.tfvars`. Only this environment gets a new password.

```bash
terraform plan -var-file=$ENV.tfvars
```

Read the plan before applying. Expect: the database updated in place (new password, settings such as Multi-AZ and backup retention brought back in line) and a new version of the secret. If the plan wants to destroy or replace the database, stop.

```bash
terraform apply -var-file=$ENV.tfvars
```

Running tasks still hold the old password, so `/orders` fails from this apply until the tasks restart. Restart them straight away:

```bash
aws ecs update-service --cluster $CLUSTER --service orders-api --force-new-deployment
aws ecs wait services-stable --cluster $CLUSTER --services orders-api
```

Commit the `db_password_version` change. Some database settings (Multi-AZ, backup retention) are applied by RDS in the next maintenance window, not immediately.

### Step 6. Verify

```bash
curl -i https://app.example.com/orders
aws logs tail /ecs/eafoods-$ENV/orders-api --since 10m
```

Expect 200, the data as it was at the restore time, and no database errors in the log.

To back out: rename `$DB` to `$DB-restore` and `$DB-old` back to `$DB`, then repeat step 5.

### Step 7. Clean up

Keep the old instance for a few days in case something from it is needed. Then delete it with a final snapshot. Prod has deletion protection, so turn that off first.

```bash
aws rds modify-db-instance --db-instance-identifier $DB-old \
  --no-deletion-protection --apply-immediately

aws rds delete-db-instance --db-instance-identifier $DB-old \
  --final-db-snapshot-identifier $DB-old-final
```

Write down the restore time and what was lost.

## 3. Alarms

Each service has four alarms, and each environment has one for the load balancer. They notify the SNS topic `eafoods-<environment>-alarms`.

Useful commands for all of them:

```bash
aws logs tail /ecs/eafoods-$ENV/orders-api --since 15m
aws logs tail /ecs/eafoods-$ENV/notify-svc --since 15m

aws ecs describe-services --cluster $CLUSTER --services orders-api notify-svc \
  --query 'services[].{name:serviceName,running:runningCount,desired:desiredCount,events:events[0:5].message}'
```

### 5xx rate above 5%

Meaning: more than 5% of requests to this service returned a 5xx from the application. Users are seeing errors.

Check first:

1. Was there a deploy in the last hour? If yes, roll back (section 1) and investigate afterwards.
2. The service log for stack traces.
3. For orders-api, the database: `aws rds describe-db-instances --query 'DBInstances[].{id:DBInstanceIdentifier,status:DBInstanceStatus}'`. `/orders` fails when MySQL is unreachable, while `/health` stays green.
4. For orders-api, "Access denied" in the log means the database password and the secret differ, or the tasks started before the password was changed. Restart the tasks so they read the secret again:

   ```bash
   aws ecs update-service --cluster $CLUSTER --service orders-api --force-new-deployment
   ```

   If it still fails, raise `db_password_version` in `$ENV.tfvars`, apply, and restart the tasks again. That writes one new password to both the database and the secret.

### CPU above 80%

Meaning: the tasks of this service are close to their CPU limit. Responses will slow down and health checks may start to fail.

Check first:

1. Is traffic up? Look at the ALB request count in CloudWatch.
2. Was there a deploy? A new release may be using more CPU. Roll back if so.
3. To relieve it now, add tasks:

   ```bash
   aws ecs update-service --cluster $CLUSTER --service orders-api --desired-count 4
   ```

   There is no autoscaling. Make the change permanent in `prod.tfvars`, or the next `terraform apply` sets the count back. `desired_count` there applies to both services.

### Unhealthy targets above 0

Meaning: at least one task is failing the ALB health check on `/health`. If every target is unhealthy the ALB "fails open" and still sends requests to them, so users see slow or failing responses, not a clean outage.

Check first:

1. The service events from the command above. They say why tasks stop: failed health check or out of memory. (A task that cannot pull its image or read the secret never registers, so it does not raise this alarm; it shows in the same events.)
2. Stopped tasks and their reason:

   ```bash
   aws ecs list-tasks --cluster $CLUSTER --service-name orders-api --desired-status STOPPED
   aws ecs describe-tasks --cluster $CLUSTER --tasks <task arn> \
     --query 'tasks[].{reason:stoppedReason,container:containers[0].reason}'
   ```

3. If it started with a deploy, the circuit breaker should already be rolling back. If it has not, roll back by hand (section 1).
4. If tasks cannot pull images or read the secret and nothing was deployed, suspect the NAT gateway. It is the only way out of the private subnets.
5. For orders-api, a task that cannot reach the database fails at start because it runs migrations first. Check the RDS status.

### No healthy targets

Meaning: for 3 minutes no task of this service passed the health check, or no task was registered at all. With no registered task the ALB answers 503. With registered but unhealthy tasks it still forwards to them (fail open), so expect errors or timeouts.

Check first:

1. `desiredCount` and `runningCount` from the describe-services command above. Zero desired means someone scaled it down, or the environment was only just created.
2. The service events. Tasks that cannot pull their image or read the secret never register; the events say which.
3. If nothing was deployed and tasks cannot pull images, suspect the NAT gateway. It is the only way out of the private subnets.
4. If it started with a deploy, roll back (section 1).

### ALB 5xx

Meaning: the load balancer itself returned 502, 503 or 504. The application did not answer: a task crashed mid-request, hung, or no task was there.

Check first:

1. Whether "no healthy targets" or "unhealthy targets" is also in ALARM. If so, follow that section.
2. 504 with healthy targets usually means a request waited too long, most often on the database.
3. A short burst during a deploy can be normal while tasks are replaced. If it does not clear when the deploy finishes, roll back.
