# terraform-aws-demo

A modular, production-shaped Terraform stack for AWS: a multi-AZ VPC, a hardened
IAM/KMS/security-group baseline, an encrypted S3 bucket, CloudWatch logging,
Systems Manager access without SSH, an optional ALB + Auto Scaling Group, and an
optional site-to-site VPN.

---

## Read this first - verification status

This code has **not been run through `terraform init`, `validate`, `plan` or
`apply`**. It was written without access to a Terraform binary or the provider
registry. Treat it as a reviewed starting point, not a tested artifact.

Specific items that could not be verified and should be checked before use:

| Item | Where | What to check |
|---|---|---|
| AWS provider major version | `versions.tf` (x6) | Pinned `~> 5.60`. A 6.x line exists; the current recommendation is unconfirmed. See <https://registry.terraform.io/providers/hashicorp/aws/latest> |
| AL2023 AMI SSM parameter path | `modules/compute/variables.tf` | `aws ssm get-parameters-by-path --path /aws/service/ami-amazon-linux-latest` |
| S3-native state locking (`use_lockfile`) | `backend.tf.example` | Minimum Terraform version unconfirmed. DynamoDB locking is used instead. |
| `amazon-cloudwatch-agent` in AL2023 repos | user-data template | Not confirmed available in every region. User data fails soft if absent. |
| ELB SSL policy name | `modules/compute/variables.tf` | `ELBSecurityPolicy-TLS13-1-2-2021-06` - confirm it is still current |
| VPN pre-shared key constraints | `modules/vpn/variables.tf` | Length/character rules stated approximately; confirm in AWS VPN docs |
| ALB access log bucket policy | deliberately omitted | Region-dependent principal. See `docs/TROUBLESHOOTING.md` |

The first thing to run is `terraform init && terraform validate`.

---

## Contents

| Path | Purpose |
|---|---|
| `bootstrap/` | Creates the S3 bucket, KMS key and DynamoDB lock table used as the remote backend |
| `modules/networking/` | VPC, subnets, IGW, NAT, route tables, flow logs, VPC endpoints |
| `modules/security/` | KMS CMK, EC2 IAM role with SSM, security group topology |
| `modules/storage/` | Encrypted, versioned S3 bucket and the scoped IAM policy for it |
| `modules/compute/` | Launch template, ASG, target-tracking scaling, ALB, alarms |
| `modules/vpn/` | Customer gateway, virtual private gateway, VPN connection, routing |
| `docs/` | Architecture, deployment, lab and troubleshooting guides |

---

## Prerequisites

| Requirement | Notes |
|---|---|
| Terraform | `>= 1.5.0` (the `required_version` constraint). Install from the official HashiCorp releases page. |
| AWS CLI | v2 recommended, for `aws sso login`, Session Manager, and post-deploy verification. |
| Session Manager plugin | Required for `aws ssm start-session`. Distributed separately from the AWS CLI. |
| AWS credentials | An IAM role or user with the permissions listed below. |
| An AWS account you can afford to run things in | NAT Gateways, interface endpoints, ALBs and VPN connections all bill hourly even at zero traffic. |

Check your tooling:

```bash
terraform version
aws --version
aws sts get-caller-identity
session-manager-plugin --version
```

### Version pins

| Component | Constraint in this repo |
|---|---|
| Terraform | `>= 1.5.0` |
| `hashicorp/aws` | `~> 5.60` |
| `hashicorp/random` | `~> 3.6` |

> Update the AWS provider constraint in **six** files if you change it: the root
> `versions.tf` plus one per module.

---

## IAM permissions needed

The principal running Terraform needs to create and destroy resources across
these services. The fastest way to get a lab moving is a broad managed policy;
the right way for a shared account is a scoped policy plus a permissions
boundary.

**Services touched:**

| Service | Why |
|---|---|
| `ec2:*` (VPC, subnets, route tables, IGW, NAT, EIP, security groups, launch templates, VPC endpoints, VPN) | Networking and compute |
| `elasticloadbalancing:*` | ALB, target groups, listeners |
| `autoscaling:*` | ASG, scaling policies, instance refresh |
| `iam:*` on roles/policies/instance profiles | Instance role, flow-log role, bucket policy |
| `kms:*` | CMK creation, key policy, alias |
| `s3:*` | Application bucket and state bucket |
| `logs:*` | Log groups, retention, encryption |
| `cloudwatch:*` | Metric alarms |
| `dynamodb:*` (bootstrap only) | State lock table |
| `ssm:GetParameter`, `ssm:GetParameters` | AMI lookup |
| `sts:GetCallerIdentity` | Account/region discovery |

**Lab shortcut (do not use in a shared or production account):** attach
`arn:aws:iam::aws:policy/AdministratorAccess` to a dedicated sandbox role.

**IAM-specific note:** creating IAM roles requires `iam:CreateRole`,
`iam:PutRolePolicy`, `iam:AttachRolePolicy`, `iam:PassRole` and
`iam:CreateInstanceProfile`. If your organisation enforces a permissions
boundary, you will additionally need `iam:PutRolePermissionsBoundary` and your
own principal must be permitted to attach that specific boundary. Uncomment the
`permissions_boundary` line in `modules/security/main.tf` and set it.

`iam:PassRole` is the one people forget. Without it, the ASG cannot hand the
instance profile to launching instances.

---

## Quick start

```bash
# 1. Enter the project
cd "dmeo 22"

# 2. Create the remote state backend (one time per account+region)
cd bootstrap
terraform init
terraform apply -var="project_name=acme-platform" -var="aws_region=eu-west-1"
terraform output -raw backend_hcl > ../backend.hcl
cd ..

# 3. Point the root stack at that backend
cp backend.tf.example backend.tf
#    Then either edit backend.tf with real values, or strip it back to a
#    partial block and rely on backend.hcl. See docs/DEPLOYMENT.md.

# 4. Configure inputs
cp terraform.tfvars.example terraform.tfvars
$EDITOR terraform.tfvars

# 5. Initialise, validate, plan
terraform init -backend-config=backend.hcl
terraform fmt -recursive -check
terraform validate
terraform plan -var-file=envs/dev.tfvars -out=dev.tfplan

# 6. Apply
terraform apply dev.tfplan
```

---

## Deploy

```bash
# Format and validate before every plan
terraform fmt -recursive
terraform validate

# Plan into a file so apply is deterministic
terraform plan -var-file=envs/dev.tfvars -out=dev.tfplan

# Review the plan in a readable form
terraform show dev.tfplan

# Apply exactly what you reviewed
terraform apply dev.tfplan

# Read the outputs
terraform output
terraform output -raw alb_url
```

Target a single module while iterating (use sparingly; it skips dependency
refresh and can hide drift):

```bash
terraform plan -target=module.networking -var-file=envs/dev.tfvars
```

---

## Verify

```bash
# Load balancer responds
curl -I "$(terraform output -raw alb_url)"

# Instances registered as managed nodes in Systems Manager
aws ssm describe-instance-information \
  --query 'InstanceInformationList[].{Id:InstanceId,Ping:PingStatus,Name:ComputerName}' \
  --output table

# Open a shell without SSH, a bastion, or a key pair
aws ssm start-session --target <instance-id>

# Application logs are flowing
aws logs tail "$(terraform output -raw app_log_group_name)" --follow

# The bucket is private and encrypted
BUCKET=$(terraform output -raw app_bucket_name)
aws s3api get-public-access-block --bucket "$BUCKET"
aws s3api get-bucket-encryption --bucket "$BUCKET"
```

---

## Cleanup

```bash
# 1. Destroy the main stack
terraform destroy -var-file=envs/dev.tfvars

# If the S3 bucket blocks destruction because it holds objects, either set
# s3_force_destroy = true and re-apply first, or empty it manually:
BUCKET=$(terraform output -raw app_bucket_name)
aws s3 rm "s3://$BUCKET" --recursive

# 2. Destroy the backend (only when nothing else uses it)
#    Both the bucket and the lock table carry prevent_destroy. Remove those
#    lifecycle blocks first, then:
cd bootstrap
terraform destroy
```

**Cost warning.** The following bill continuously regardless of traffic:

- NAT Gateway (hourly + per GB) - the single largest line item in most labs
- Interface VPC endpoints (hourly per endpoint per AZ + per GB)
- Application Load Balancer (hourly + LCU)
- Site-to-Site VPN connection (hourly)
- Elastic IPs

Set `enable_nat_gateway = false`, `enable_interface_endpoints = false` and
`enable_load_balancer = false` when you are not actively using them, or destroy
the stack between sessions. Exact pricing varies by region and changes over time
- check the AWS pricing pages rather than relying on remembered figures.

---

## Further reading

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) - topology, ASCII diagram, design decisions
- [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) - backend setup, environments, CI/CD
- [`docs/LAB_GUIDE.md`](docs/LAB_GUIDE.md) - hands-on exercises
- [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) - IAM, backend, locking, CIDR and SG failures
