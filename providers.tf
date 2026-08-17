###############################################################################
# Provider configuration
#
# default_tags applies the common tag set to every taggable resource created by
# this provider. Resources still add their own `Name` tag on top.
#
# Caveat: default_tags do NOT reliably propagate to instances launched by an
# Auto Scaling Group. The compute module therefore sets explicit
# tag_specifications on the launch template.
###############################################################################

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}
