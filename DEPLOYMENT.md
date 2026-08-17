# Deployment guide

## 1. Remote backend

Terraform state contains resource IDs, and in this stack it contains VPN
pre-shared keys. It must not live on a laptop.

### One-time bootstrap

The backend resources have to exist before the main stack can use them, so the
`bootstrap/` stack keeps its own local state.

```bash
cd bootstrap
terraform init
terraform plan  -var="project_name=acme-platform" -var="aws_region=eu-west-1"
terraform apply -var="project_name=acme-platform" -var="aws_region=eu-west-1"

terraform output backend_hcl
terraform output -raw backend_hcl > ../backend.hcl
cd ..
```

This creates:

- An S3 bucket named `<project>-tfstate-<account-id>-<region>`, versioned and
  SSE-KMS encrypted, with a policy that denies non-TLS access
- A KMS key with rotation enabled, aliased `alias/<project>-tfstate`
- A DynamoDB table named `<project>-tfstate-locks` with hash key `LockID`

Both the bucket and the table carry `prevent_destroy = true`.

### Wiring the main stack

Two supported patterns.

**Pattern A - partial configuration (recommended).** Keep `backend.tf` minimal
and supply everything else at init time. This lets one codebase serve multiple
accounts and environments.

`backend.tf`:

```hcl
terraform {
  backend "s3" {}
}
```

Then:

```bash
terraform init -backend-config=backend.hcl
```

**Pattern B - inline configuration.** Copy `backend.tf.example` to `backend.tf`
and fill in real values. Simpler, but the file now contains account-specific
details and cannot be reused across environments without editing.

### State key convention

Give every environment its own key. Never share one state file across
environments.

```
s3://<bucket>/acme-platform/dev/terraform.tfstate
s3://<bucket>/acme-platform/prod/terraform.tfstate
```

### Locking

The `dynamodb_table` argument enables state locking. Two engineers running
`apply` at once will see the second one blocked rather than corrupting state.

> Recent Terraform versions also support S3-native locking via `use_lockfile`,
> removing the DynamoDB dependency. **The minimum Terraform version that
> introduced this could not be verified.** Check
> <https://developer.hashicorp.com/terraform/language/backend/s3> before
> switching. Until then, DynamoDB is the safe choice.

## 2. Environments

Separate environments by var-file and by state key:

```bash
# Development
terraform init -backend-config=backend.hcl \
  -backend-config="key=acme-platform/dev/terraform.tfstate"
terraform plan  -var-file=envs/dev.tfvars -out=dev.tfplan
terraform apply dev.tfplan

# Production (usually a different AWS account entirely)
terraform init -reconfigure -backend-config=backend-prod.hcl \
  -backend-config="key=acme-platform/prod/terraform.tfstate"
terraform plan  -var-file=envs/prod.tfvars -out=prod.tfplan
terraform apply prod.tfplan
```

For anything beyond two environments, consider Terraform workspaces or a
directory-per-environment layout. Workspaces share one backend configuration but
separate state; a directory layout is more verbose but makes drift between
environments visible in code review.

## 3. Standard workflow

```bash
terraform fmt -recursive          # canonical formatting
terraform validate                # syntax and type checking
terraform plan -out=tfplan        # save the plan
terraform show tfplan             # human review
terraform apply tfplan            # apply exactly what was reviewed
```

Always `plan -out` then `apply <file>`. Running a bare `terraform apply` re-plans
against whatever the world looks like at that moment, which is not necessarily
what you reviewed.

## 4. Order of operations on first apply

Terraform derives ordering from references, but it is useful to know what is
happening:

1. VPC, subnets, IGW
2. EIPs and NAT Gateways (depend on the IGW)
3. Route tables, routes, associations
4. KMS key and alias
5. IAM role, managed-policy attachments, instance profile
6. Security groups
7. S3 bucket, then its configuration sub-resources, then the bucket policy
8. IAM policy for the bucket, attached to the instance role
9. CloudWatch log groups (need the KMS key policy to be in place)
10. VPC endpoints
11. Launch template, ALB, target group, listeners
12. Auto Scaling Group, scaling policy, alarms
13. VPN resources, if enabled

The ASG apply is usually the slowest step because `wait_for_capacity_timeout`
holds until instances pass health checks.

## 5. Updating a running stack

**Changing the launch template** (AMI, instance type, user data) triggers an
instance refresh. The ASG replaces instances in a rolling fashion, keeping at
least 50% of capacity healthy. Watch it:

```bash
aws autoscaling describe-instance-refreshes \
  --auto-scaling-group-name "$(terraform output -raw autoscaling_group_name)"
```

**Changing `single_nat_gateway` from `true` to `false`** creates additional NAT
Gateways and rewrites private routes. Brief egress interruption per AZ.

**Changing `vpc_cidr`** forces VPC replacement, which destroys everything in it.
Plan carefully. Terraform will show this as `-/+ destroy and then create
replacement`; do not skim past it.

**Changing VPN tunnel inside CIDRs or PSKs** replaces the VPN connection and
drops the tunnels. Coordinate with the network team.

## 6. CI/CD sketch

```yaml
# Illustrative only - adapt to your CI system.
plan:
  steps:
    - assume role via OIDC (no long-lived keys)
    - terraform fmt -recursive -check
    - terraform init -backend-config=backend.hcl
    - terraform validate
    - terraform plan -var-file=envs/${ENV}.tfvars -out=tfplan
    - upload tfplan as a build artifact

apply:
  needs: [plan, manual-approval]
  steps:
    - download tfplan
    - terraform apply -auto-approve tfplan
```

Use GitHub Actions OIDC (or your platform's equivalent) with
`sts:AssumeRoleWithWebIdentity` rather than storing AWS access keys. Scope the
trust policy to your specific repository and branch.

Consider adding `tfsec`, `checkov` or `terraform-compliance` to the plan stage.
