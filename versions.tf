###############################################################################
# Terraform and provider version constraints
#
# NOTE: Verify the current AWS provider major version at
#       https://registry.terraform.io/providers/hashicorp/aws/latest
#       before adopting this file. The pin below reflects the 5.x line.
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}
