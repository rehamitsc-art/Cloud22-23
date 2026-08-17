# Lab guide

Hands-on exercises against the deployed stack. Each lab states its cost impact.

**Before starting:** deploy with `envs/dev.tfvars` and confirm outputs exist.

```bash
terraform output
```

---

## Lab 1 - Read the plan before you trust it

*Cost: none.*

1. Run a plan without applying:
   ```bash
   terraform plan -var-file=envs/dev.tfvars -out=lab1.tfplan
   terraform show lab1.tfplan | less
   ```
2. Find the `aws_vpc.this` resource. Note that `cidr_block` is a known value.
3. Find `aws_nat_gateway.this[0]`. Note `public_ip` is `(known after apply)`.
4. Convert the plan to JSON and count the resources:
   ```bash
   terraform show -json lab1.tfplan | jq '.resource_changes | length'
   terraform show -json lab1.tfplan | jq -r '.resource_changes[].address' | sort
   ```

**Question:** why can Terraform tell you the VPC CIDR up front but not the NAT
Gateway's public IP?

---

## Lab 2 - Reach an instance with no SSH key and no public IP

*Cost: none beyond what is already running.*

1. List managed nodes:
   ```bash
   aws ssm describe-instance-information \
     --query 'InstanceInformationList[].{Id:InstanceId,Ping:PingStatus}' \
     --output table
   ```
2. Start a session:
   ```bash
   aws ssm start-session --target <instance-id>
   ```
3. Inside the session, confirm there is no public IP:
   ```bash
   TOKEN=$(curl -sX PUT "http://169.254.169.254/latest/api/token" \
     -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
   curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
     http://169.254.169.254/latest/meta-data/public-ipv4
   # Expect a 404 - there is no public IP.
   ```
4. Confirm IMDSv1 is refused:
   ```bash
   curl -s -o /dev/null -w "%{http_code}\n" \
     http://169.254.169.254/latest/meta-data/instance-id
   # Expect 401.
   ```

**Question:** which three things had to be true for step 2 to work at all?
(Hint: an IAM policy, an agent, and a network path.)

---

## Lab 3 - Prove the S3 bucket is actually locked down

*Cost: negligible.*

```bash
BUCKET=$(terraform output -raw app_bucket_name)

# Public access block is fully on
aws s3api get-public-access-block --bucket "$BUCKET"

# Default encryption is SSE-KMS with the project key
aws s3api get-bucket-encryption --bucket "$BUCKET"

# Versioning is enabled
aws s3api get-bucket-versioning --bucket "$BUCKET"

# Upload, overwrite, and observe versions accumulate
echo "v1" > /tmp/demo.txt && aws s3 cp /tmp/demo.txt "s3://$BUCKET/demo.txt"
echo "v2" > /tmp/demo.txt && aws s3 cp /tmp/demo.txt "s3://$BUCKET/demo.txt"
aws s3api list-object-versions --bucket "$BUCKET" --prefix demo.txt \
  --query 'Versions[].{Ver:VersionId,Latest:IsLatest,Modified:LastModified}' \
  --output table
```

Now try to break the TLS rule (this should fail):

```bash
# Endpoint forced to HTTP - the bucket policy denies it.
aws s3api get-object --bucket "$BUCKET" --key demo.txt /tmp/out.txt \
  --endpoint-url "http://s3.$(terraform output -raw aws_region).amazonaws.com"
```

**Question:** the request above is denied by the *bucket policy*, not by IAM.
Why does having `s3:GetObject` in your IAM policy not help?

---

## Lab 4 - Watch the Auto Scaling Group heal itself

*Cost: one extra instance-hour.*

1. Note the current instances:
   ```bash
   ASG=$(terraform output -raw autoscaling_group_name)
   aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
     --query 'AutoScalingGroups[0].Instances[].{Id:InstanceId,Health:HealthStatus,State:LifecycleState}' \
     --output table
   ```
2. Terminate one deliberately:
   ```bash
   aws autoscaling terminate-instance-in-auto-scaling-group \
     --instance-id <instance-id> --should-decrement-desired-capacity
   ```
   (Drop `--should-decrement-desired-capacity` to watch a replacement launch.)
3. Watch activity:
   ```bash
   aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" \
     --max-items 5 \
     --query 'Activities[].{Time:StartTime,Status:StatusCode,Cause:Description}' \
     --output table
   ```
4. Confirm the ALB removed the target and re-added the replacement:
   ```bash
   TG=$(aws elbv2 describe-target-groups \
     --query 'TargetGroups[0].TargetGroupArn' --output text)
   aws elbv2 describe-target-health --target-group-arn "$TG" --output table
   ```

**Question:** `health_check_grace_period` is 300 seconds. What happens if the
application takes 400 seconds to start?

---

## Lab 5 - Trigger a rolling instance refresh

*Cost: temporary extra instance-hours.*

1. Edit `modules/compute/templates/user_data.sh.tftpl` - change the `<h1>` text.
2. Plan and apply:
   ```bash
   terraform plan -var-file=envs/dev.tfvars -out=lab5.tfplan
   terraform apply lab5.tfplan
   ```
3. Watch the refresh:
   ```bash
   aws autoscaling describe-instance-refreshes \
     --auto-scaling-group-name "$(terraform output -raw autoscaling_group_name)" \
     --query 'InstanceRefreshes[0].{Status:Status,Pct:PercentageComplete,Reason:StatusReason}'
   ```
4. Poll the ALB throughout and confirm you never get a connection error:
   ```bash
   while true; do
     curl -s -o /dev/null -w "%{http_code} " "$(terraform output -raw alb_url)"
     sleep 2
   done
   ```

**Question:** `min_healthy_percentage = 50` with a desired capacity of 1 - what
does that actually mean in practice?

---

## Lab 6 - Cause and then diagnose a CIDR conflict

*Cost: none (this lab never applies).*

1. Set overlapping ranges in a scratch var-file:
   ```hcl
   vpc_cidr         = "10.20.0.0/16"
   enable_vpn       = true
   vpn_remote_cidrs = ["10.20.50.0/24"] # inside the VPC CIDR
   ```
2. Run `terraform plan`. Terraform will accept it - nothing in HCL catches this.
3. Reason about what would happen: a route for `10.20.50.0/24` pointing at the
   VGW competes with the VPC's own local route. AWS always prefers the local
   route, so on-premises hosts in that range become unreachable, silently.

**Question:** where should this check live, given Terraform will not catch it?
(Consider a `validation` block using `cidrsubnet`/`cidrnetmask`, a
policy-as-code tool, or a pre-commit hook.)

---

## Lab 7 - Break a health check and read the evidence

*Cost: none.*

1. Temporarily change the target group health check path to something that does
   not exist:
   ```bash
   terraform plan -var-file=envs/dev.tfvars \
     -var='health_check_path=/nope' -out=lab7.tfplan
   terraform apply lab7.tfplan
   ```
2. Watch targets go unhealthy, then read *why*:
   ```bash
   aws elbv2 describe-target-health --target-group-arn <tg-arn> \
     --query 'TargetHealthDescriptions[].{Id:Target.Id,State:TargetHealth.State,Reason:TargetHealth.Reason,Desc:TargetHealth.Description}' \
     --output table
   ```
3. Note the difference between `Target.ResponseCodeMismatch` (network path is
   fine, app returned the wrong code) and `Target.Timeout` (traffic never
   arrived - a security group or routing problem).
4. Revert.

**Question:** if you saw `Target.Timeout` instead, what are the three most likely
causes, in order of probability?

---

## Cleanup after labs

```bash
aws s3 rm "s3://$(terraform output -raw app_bucket_name)" --recursive
terraform destroy -var-file=envs/dev.tfvars
```
