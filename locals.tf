###############################################################################
# Locals: derived names, CIDR math, and the canonical tag set
###############################################################################

locals {
  # Lower-cased, hyphenated prefix used for every resource name.
  name_prefix = lower(replace("${var.project_name}-${var.environment}", "_", "-"))

  # Take the first N available AZs in the region.
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  # Deterministic subnet layout carved out of the VPC CIDR.
  #   With vpc_cidr = 10.20.0.0/16 and subnet_newbits = 8:
  #     public  -> 10.20.0.0/24,  10.20.1.0/24,  10.20.2.0/24
  #     private -> 10.20.10.0/24, 10.20.11.0/24, 10.20.12.0/24
  # The offset of 10 leaves room to grow the public tier without renumbering.
  public_subnet_cidrs = [
    for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, var.subnet_newbits, i)
  ]

  private_subnet_cidrs = [
    for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, var.subnet_newbits, i + 10)
  ]

  # Common tags applied via provider default_tags.
  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "terraform"
      Owner       = var.owner
      CostCenter  = var.cost_center
      Repository  = var.repository_url
    },
    var.additional_tags
  )
}
