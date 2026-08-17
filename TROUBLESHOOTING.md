# Troubleshooting

Organised by the error you actually see.

---

## IAM permissions

### `AccessDenied` / `UnauthorizedOperation` during apply

**Symptom**
```
Error: creating EC2 VPC: UnauthorizedOperation: You are not authorized to
perform this operation. ... Encoded authorization failure message: <blob>
```

**Diagnosis.** Decode the message - it names the exact action and resource:

```bash
aws sts decode-authorization-message --encoded-message "<blob>" \
  --query DecodedMessage --output text | jq .
```

Confirm which identity you are actually using:

```bash
aws sts get-caller-identity
```

**Common causes**

| Cause | Fix |
|---|---|
| Wrong profile / expired SSO session | `aws sso login --profile <p>`; `export AWS_PROFILE=<p>` |
| Missing `iam:PassRole` | Add `iam:PassRole` on the instance role ARN. Without it, the ASG cannot attach the instance profile. |
| A Service Control Policy at the org level | SCP denials cannot be fixed in the account. Contact your org admin - the decoded message will name the SCP. |
| A permissions boundary on your own principal | Your effective permissions are the intersection of policy and boundary. |

### `iam:CreateRole` fails with `AccessDenied` on a boundary

If your org requires every role to carry a permissions boundary, you must both
attach it and be allowed to attach that specific boundary. Uncomment
`permissions_boundary` in `modules/security/main.tf` and set the ARN.

### Instance profile not usable immediately

**Symptom.** The ASG launches instances that fail with a role-related error on
first attempt, then succeed on retry.

**Cause.** IAM is eventually consistent. Instance profile propagation can lag
role creation by a few seconds.

**Fix.** Usually self-resolving. If it recurs, add an explicit dependency or a
short `time_sleep` between the instance profile and the launch template.

### Instances never appear in Systems Manager

Check, in order:

1. **IAM** - is `AmazonSSMManagedInstanceCore` attached to the instance role?
   ```bash
   aws iam list-attached-role-policies --role-name <prefix>-ec2-role
   ```
2. **Instance profile** - is it actually on the instance?
   ```bash
   aws ec2 describe-instances --instance-ids <id> \
     --query 'Reservations[].Instances[].IamInstanceProfile'
   ```
3. **Network path** - the agent needs to reach `ssm`, `ssmmessages` and
   `ec2messages`. With `enable_nat_gateway = false` you *must* have
   `enable_interface_endpoints = true`.
4. **Endpoint security group** - must allow 443 from the VPC CIDR.
5. **Private DNS** - `private_dns_enabled = true` on the interface endpoints, and
   `enable_dns_support` + `enable_dns_hostnames` on the VPC.
6. **Agent** - from the console output or a session on another instance:
   ```bash
   sudo systemctl status amazon-ssm-agent
   sudo cat /var/log/amazon/ssm/amazon-ssm-agent.log
   ```

---

## Backend issues

### `Error: Backend configuration changed`

**Cause.** `backend.tf` or the `-backend-config` values differ from what is
recorded in `.terraform/terraform.tfstate`.

**Fix**

```bash
# Migrate existing state into the new backend
terraform init -migrate-state -backend-config=backend.hcl

# Or discard local backend cache and start fresh (state in S3 is untouched)
terraform init -reconfigure -backend-config=backend.hcl
```

### `Failed to get existing workspaces: S3 bucket does not exist`

The bootstrap stack has not been applied, or you are pointed at the wrong region.
Backend `region` must match where the bucket actually lives.

```bash
aws s3api head-bucket --bucket <state-bucket>
aws s3api get-bucket-location --bucket <state-bucket>
```

### `AccessDenied` reading or writing state

The backend principal needs, at minimum:

- `s3:ListBucket` on the bucket
- `s3:GetObject`, `s3:PutObject`, `s3:DeleteObject` on `<bucket>/<key>`
- `kms:Decrypt`, `kms:GenerateDataKey` on the state KMS key
- `dynamodb:GetItem`, `PutItem`, `DeleteItem` on the lock table

Missing the KMS permissions produces an S3 `AccessDenied` that looks like a
bucket policy problem. Check the key policy too.

### Backend variables cannot be interpolated

**Symptom**
```
Error: Variables not allowed in backend configuration
```

**Cause.** Backend blocks are evaluated before variables exist. This is by
design and will not change.

**Fix.** Use partial configuration and pass values via `-backend-config`.

---

## State locking

### `Error acquiring the state lock`

```
Error: Error acquiring the state lock
Lock Info:
  ID:        3f2a...
  Path:      bucket/key/terraform.tfstate
  Operation: OperationTypeApply
  Who:       user@host
  Created:   2026-08-10 09:14:22 UTC
```

**First: find out whether it is genuinely stale.** Someone may be mid-apply. Ask
before you force anything - breaking a live lock can corrupt state.

```bash
aws dynamodb scan --table-name <lock-table> \
  --query 'Items[].{LockID:LockID.S,Info:Info.S}' --output table
```

**If the process is genuinely dead** (CI job killed, laptop crashed):

```bash
terraform force-unlock <LOCK-ID>
```

Only use `-force` if you are certain. If `force-unlock` itself fails, delete the
item directly:

```bash
aws dynamodb delete-item --table-name <lock-table> \
  --key '{"LockID":{"S":"<bucket>/<key>-md5"}}'
```

The exact `LockID` value comes from the scan above - do not guess it.

### Locks not being taken at all

If two applies run simultaneously with no error, `dynamodb_table` is missing from
your backend configuration. Check the rendered backend:

```bash
cat .terraform/terraform.tfstate | jq '.backend.config'
```

### Recovering from corrupted state

The state bucket is versioned specifically for this.

```bash
aws s3api list-object-versions --bucket <state-bucket> --prefix <key> \
  --query 'Versions[].{Ver:VersionId,Modified:LastModified,Size:Size}' --output table

aws s3api get-object --bucket <state-bucket> --key <key> \
  --version-id <good-version> restored.tfstate

terraform state push restored.tfstate
```

Always `terraform state pull > backup.tfstate` before any surgery.

---

## CIDR conflicts

### `InvalidSubnet.Conflict` on apply

**Symptom**
```
Error: creating EC2 Subnet: InvalidSubnet.Conflict: The CIDR '10.20.1.0/24'
conflicts with another subnet
```

**Cause.** Two computed subnet CIDRs overlap. With the default locals this
happens if you set `subnet_newbits` too low relative to `az_count`. The private
tier is offset by 10, so with `subnet_newbits = 2` there are only four possible
subnets and index 10 does not exist.

**Fix.** Check the arithmetic before applying:

```bash
terraform console
> cidrsubnet("10.20.0.0/16", 8, 0)
> cidrsubnet("10.20.0.0/16", 8, 10)
```

Rule of thumb: `2^subnet_newbits` must exceed `az_count + 10`.

### Silent blackholing over the VPN

**Symptom.** The tunnel shows `UP`, but on-premises hosts are unreachable, and
there is no error anywhere.

**Cause.** `vpn_remote_cidrs` overlaps `vpc_cidr`. AWS always prefers the VPC's
local route over any propagated or static route, so traffic destined for the
overlapping range never leaves the VPC.

**Fix.** Re-address one side. There is no routing trick that fixes a genuine
overlap. Check before you build:

```bash
python3 - <<'PY'
import ipaddress
vpc = ipaddress.ip_network("10.20.0.0/16")
for r in ["192.168.100.0/24", "10.20.50.0/24"]:
    n = ipaddress.ip_network(r)
    print(r, "OVERLAPS" if vpc.overlaps(n) else "ok")
PY
```

### Cannot expand the VPC CIDR

A VPC's primary CIDR is immutable. Changing `vpc_cidr` forces replacement of the
VPC and everything in it. If you need more space, add a secondary CIDR block via
`aws_vpc_ipv4_cidr_block_association` instead - the primary stays as it is.

### `InvalidParameterValue: CIDR block sizes must be between /16 and /28`

AWS constrains both VPC and subnet prefix lengths. A `/8` VPC is not allowed;
neither is a `/29` subnet. The `vpc_cidr` validation block catches the obvious
case, but check subnet math with `terraform console`.

---

## Security group problems

### ALB targets stuck `unhealthy`

Read the reason code first - it tells you which layer is broken:

```bash
aws elbv2 describe-target-health --target-group-arn <arn> \
  --query 'TargetHealthDescriptions[].{Id:Target.Id,State:TargetHealth.State,Reason:TargetHealth.Reason,Desc:TargetHealth.Description}' \
  --output table
```

| Reason | Meaning | Where to look |
|---|---|---|
| `Target.Timeout` | Traffic never reached the instance | `app_sg` ingress, route tables, NACLs |
| `Target.ResponseCodeMismatch` | App replied with an unexpected status | `health_check_path`, `matcher` range, the app itself |
| `Target.FailedHealthChecks` | Connection refused or reset | Service not listening on `app_port` |
| `Target.NotRegistered` | ASG has not attached it yet | `target_group_arns`, grace period |
| `Elb.InitialHealthChecking` | Still warming up | Wait |

### `app_sg` does not accept traffic from the ALB

Verify the rule references the **security group ID**, not a CIDR:

```bash
aws ec2 describe-security-groups --group-ids <app-sg-id> \
  --query 'SecurityGroups[0].IpPermissions' --output json
```

You should see `UserIdGroupPairs` containing the ALB SG ID, and an empty
`IpRanges`. If you see `0.0.0.0/0` in `IpRanges`, the `enable_load_balancer`
conditional took the wrong branch.

### `DependencyViolation` when destroying a security group

**Cause.** Something is still using it - commonly an ENI from a VPC endpoint, a
lingering ALB node, or a Lambda ENI that takes time to release.

**Find the holder:**

```bash
aws ec2 describe-network-interfaces \
  --filters Name=group-id,Values=<sg-id> \
  --query 'NetworkInterfaces[].{Id:NetworkInterfaceId,Desc:Description,Status:Status}' \
  --output table
```

**Fix.** Delete the dependent resource, or wait - AWS-managed ENIs release on
their own schedule. `create_before_destroy` on the SGs reduces how often this
bites during updates.

### Circular dependency between security groups

**Symptom**
```
Error: Cycle: aws_security_group.alb, aws_security_group.app
```

**Cause.** Two SGs referencing each other via inline `ingress`/`egress` blocks.

**Fix.** Break the cycle by moving one direction into a standalone
`aws_security_group_rule` resource (or the newer
`aws_vpc_security_group_ingress_rule`). Never mix inline blocks and standalone
rule resources on the *same* security group - Terraform will fight itself,
repeatedly adding and removing rules on every apply.

### Rules keep reappearing / disappearing on every apply

Almost always the inline-plus-standalone mixing described above. Pick one style
per security group.

---

## Compute and launch failures

### Instances launch and terminate immediately

Read the scaling activity description - it usually names the cause:

```bash
aws autoscaling describe-scaling-activities \
  --auto-scaling-group-name <asg-name> --max-items 5 \
  --query 'Activities[].{Status:StatusCode,Cause:StatusMessage}' --output table
```

Frequent causes:

| Cause | Fix |
|---|---|
| `Client.InvalidKMSKey.InvalidState` or a KMS access error | You set a customer-managed key on the EBS volume. The `AWSServiceRoleForAutoScaling` role needs `kms:CreateGrant`, `kms:Decrypt` and `kms:GenerateDataKeyWithoutPlaintext` on that key. This stack avoids the issue by using the AWS-managed EBS key. |
| `InsufficientInstanceCapacity` | Try another instance type or AZ, or use a mixed instances policy. |
| Instance type unavailable in the AZ | Not every type exists in every AZ. Check with `aws ec2 describe-instance-type-offerings --location-type availability-zone`. |
| Service quota exceeded | Check the vCPU quota for the instance family in Service Quotas. |

### `InvalidAMIID.NotFound`

The SSM parameter path resolved to nothing, or an AMI ID was hardcoded from
another region. Verify the path:

```bash
aws ssm get-parameters-by-path \
  --path /aws/service/ami-amazon-linux-latest --query 'Parameters[].Name'

aws ssm get-parameter \
  --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
  --query 'Parameter.Value' --output text
```

> The default path in `modules/compute/variables.tf` is believed correct but has
> not been verified against live AWS. Confirm it in your region before relying
> on it.

### User data did not run

```bash
aws ssm start-session --target <id>
sudo cat /var/log/user-data.log
sudo cat /var/log/cloud-init-output.log
```

The script uses `set -euo pipefail`, so any unhandled failure aborts it. Optional
components are wrapped to fail soft; `httpd` installation is deliberately fatal.

---

## ALB access logging (why it is disabled here)

Enabling `access_logs` on `aws_lb` requires a bucket policy granting the load
balancer write access. **The correct principal depends on the region.** Older
regions require a regional ELB account ID; newer regions use the
`logdelivery.elasticloadbalancing.amazonaws.com` service principal.

Which applies to your region could not be verified, so no policy is shipped.
Before enabling, consult the current "Access logs for your Application Load
Balancer" page in the ELB user guide, which publishes the authoritative
per-region table, and add the matching bucket policy statement. Getting this
wrong produces an apply-time error along the lines of `Access Denied for bucket`.

---

## CloudWatch Logs

### `InvalidParameterException` creating a KMS-encrypted log group

The KMS key policy must permit `logs.<region>.amazonaws.com`. This stack includes
that statement in `modules/security/main.tf`. If you replace the key with your
own, carry the statement across, including the
`kms:EncryptionContext:aws:logs:arn` condition.

### No logs arriving

1. Confirm the log group exists and the ASG instances have the CloudWatch Agent
   policy attached.
2. On an instance:
   ```bash
   sudo /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a status
   sudo cat /opt/aws/amazon-cloudwatch-agent/logs/amazon-cloudwatch-agent.log
   ```
3. Note that user data treats a missing `amazon-cloudwatch-agent` package as a
   warning, not a failure. Check `/var/log/user-data.log` for that warning.

---

## Terraform-level issues

### `Provider produced inconsistent final plan`

Usually a provider bug or a genuine drift between plan and apply. Try:

```bash
terraform refresh -var-file=envs/dev.tfvars
terraform plan -var-file=envs/dev.tfvars
```

If it persists, note your exact provider version and search the provider's GitHub
issues before working around it.

### `Error: Invalid count argument`

```
The "count" value depends on resource attributes that cannot be determined
until apply.
```

**Cause.** A `count` or `for_each` derives from something unknown at plan time.

**Fix.** Drive `count`/`for_each` from variables and locals, never from another
resource's computed attribute. If unavoidable, apply in two stages with
`-target`.

### Destroy hangs on NAT Gateway or ENI

NAT Gateway deletion genuinely takes several minutes, and its ENI must release
before the subnet can go. Wait it out. If Terraform times out, re-run destroy -
it is idempotent.

### Resources exist in AWS but not in state

Import them rather than recreating:

```bash
terraform import 'module.networking.aws_vpc.this' vpc-0123456789abcdef0
```

Or, with Terraform 1.5+, use `import` blocks and generate configuration:

```hcl
import {
  to = module.networking.aws_vpc.this
  id = "vpc-0123456789abcdef0"
}
```

```bash
terraform plan -generate-config-out=generated.tf
```

---

## Getting more detail

```bash
export TF_LOG=DEBUG
export TF_LOG_PATH=./terraform-debug.log
terraform apply -var-file=envs/dev.tfvars
```

`TRACE` is available but extremely verbose. Debug logs contain resource IDs and
sometimes request bodies - review before sharing.
