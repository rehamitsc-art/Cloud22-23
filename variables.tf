###############################################################################
# Root input variables
###############################################################################

# ----------------------------------------------------------------------------
# Identity / tagging
# ----------------------------------------------------------------------------

variable "project_name" {
  description = "Short project identifier. Used as the first element of every resource name."
  type        = string
  default     = "acme-platform"

  validation {
    condition     = can(regex("^[a-zA-Z0-9-]{2,24}$", var.project_name))
    error_message = "project_name must be 2-24 characters, alphanumeric and hyphens only."
  }
}

variable "environment" {
  description = "Deployment environment. Drives naming, tagging, and a few default behaviours."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "test", "stage", "prod"], var.environment)
    error_message = "environment must be one of: dev, test, stage, prod."
  }
}

variable "owner" {
  description = "Team or individual accountable for this stack. Applied as the Owner tag."
  type        = string
  default     = "platform-engineering"
}

variable "cost_center" {
  description = "Chargeback code applied as the CostCenter tag."
  type        = string
  default     = "cc-0000"
}

variable "repository_url" {
  description = "Source repository for this stack. Applied as the Repository tag for traceability."
  type        = string
  default     = "https://example.com/your-org/terraform-aws-demo"
}

variable "additional_tags" {
  description = "Extra tags merged into the common tag set applied to all resources."
  type        = map(string)
  default     = {}
}

# ----------------------------------------------------------------------------
# Region / networking
# ----------------------------------------------------------------------------

variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "eu-west-1"
}

variable "vpc_cidr" {
  description = "Primary IPv4 CIDR block for the VPC. Must not overlap with any on-premises or peered range."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block."
  }

  validation {
    condition     = tonumber(split("/", var.vpc_cidr)[1]) <= 20
    error_message = "vpc_cidr must be /20 or larger to fit the default subnet layout."
  }
}

variable "subnet_newbits" {
  description = "Additional bits added to the VPC prefix when carving subnets. 8 turns a /16 into /24s."
  type        = number
  default     = 8
}

variable "az_count" {
  description = "Number of Availability Zones to span. Two is the minimum for a highly available ALB."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 4
    error_message = "az_count must be between 2 and 4."
  }
}

variable "enable_nat_gateway" {
  description = "Create NAT Gateways so private subnets can reach the internet outbound."
  type        = bool
  default     = true
}

variable "single_nat_gateway" {
  description = "Use one shared NAT Gateway instead of one per AZ. Cheaper, but a single point of failure. Set false for production."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Send VPC Flow Logs to CloudWatch Logs."
  type        = bool
  default     = true
}

variable "enable_interface_endpoints" {
  description = "Create interface VPC endpoints for SSM, SSM Messages and EC2 Messages so private instances can use Session Manager without a NAT Gateway. Note: interface endpoints are billed hourly plus per GB."
  type        = bool
  default     = true
}

# ----------------------------------------------------------------------------
# Security
# ----------------------------------------------------------------------------

variable "allowed_ingress_cidrs" {
  description = "CIDR blocks permitted to reach the load balancer. Narrow this for anything non-public."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention in days. Must be a value CloudWatch accepts."
  type        = number
  default     = 30

  validation {
    condition = contains(
      [1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_days
    )
    error_message = "log_retention_days must be one of the retention periods CloudWatch Logs supports."
  }
}

variable "kms_deletion_window_days" {
  description = "Waiting period before a scheduled KMS key deletion completes."
  type        = number
  default     = 30
}

# ----------------------------------------------------------------------------
# Storage
# ----------------------------------------------------------------------------

variable "s3_force_destroy" {
  description = "Allow Terraform to delete a non-empty bucket. Keep false outside throwaway labs."
  type        = bool
  default     = false
}

variable "s3_noncurrent_version_expiration_days" {
  description = "Days after which non-current object versions are permanently deleted."
  type        = number
  default     = 90
}

# ----------------------------------------------------------------------------
# Compute (optional)
# ----------------------------------------------------------------------------

variable "enable_compute" {
  description = "Create the Auto Scaling Group and its launch template."
  type        = bool
  default     = true
}

variable "enable_load_balancer" {
  description = "Create an internet-facing Application Load Balancer in front of the ASG."
  type        = bool
  default     = true
}

variable "instance_type" {
  description = "EC2 instance type for the ASG."
  type        = string
  default     = "t3.micro"
}

variable "asg_min_size" {
  description = "Minimum ASG capacity."
  type        = number
  default     = 1
}

variable "asg_max_size" {
  description = "Maximum ASG capacity."
  type        = number
  default     = 3
}

variable "asg_desired_capacity" {
  description = "Desired ASG capacity at creation."
  type        = number
  default     = 2
}

variable "root_volume_size_gb" {
  description = "Size of the EBS root volume in GiB."
  type        = number
  default     = 20
}

variable "health_check_path" {
  description = "HTTP path the target group probes for health."
  type        = string
  default     = "/"
}

variable "acm_certificate_arn" {
  description = "ACM certificate ARN. When set, the ALB serves HTTPS on 443 and redirects 80 -> 443. When null, it serves plain HTTP on 80 (lab only)."
  type        = string
  default     = null
}

# ----------------------------------------------------------------------------
# Site-to-site VPN (optional)
# ----------------------------------------------------------------------------

variable "enable_vpn" {
  description = "Create the site-to-site VPN (virtual private gateway, customer gateway, and VPN connection)."
  type        = bool
  default     = false
}

variable "vpn_customer_gateway_ip" {
  description = "PLACEHOLDER. Public, internet-routable IPv4 address of your on-premises VPN device. Get this from your network team or firewall's WAN interface."
  type        = string
  default     = "203.0.113.10"
}

variable "vpn_customer_gateway_bgp_asn" {
  description = "PLACEHOLDER. BGP ASN of the on-premises device. Use 65000 (private range 64512-65534) if you are not running BGP; it is ignored when static_routes_only is true."
  type        = number
  default     = 65000
}

variable "vpn_amazon_side_asn" {
  description = "PLACEHOLDER. ASN for the AWS side of the BGP session. Must be in 64512-65534 for private ASNs."
  type        = number
  default     = 64512
}

variable "vpn_static_routes_only" {
  description = "true = static routing (you declare remote CIDRs explicitly). false = dynamic BGP. Set false only if your device speaks BGP."
  type        = bool
  default     = true
}

variable "vpn_remote_cidrs" {
  description = "PLACEHOLDER. On-premises networks reachable over the tunnel. Must NOT overlap vpc_cidr."
  type        = list(string)
  default     = ["192.168.100.0/24"]
}

variable "vpn_tunnel1_inside_cidr" {
  description = "PLACEHOLDER. /30 inside the 169.254.0.0/16 link-local range for tunnel 1. AWS reserves several /30s in that range; leave null to let AWS choose."
  type        = string
  default     = null
}

variable "vpn_tunnel2_inside_cidr" {
  description = "PLACEHOLDER. /30 for tunnel 2. Leave null to let AWS choose."
  type        = string
  default     = null
}

variable "vpn_tunnel1_preshared_key" {
  description = "PLACEHOLDER. PSK for tunnel 1. AWS constrains this (roughly 8-64 characters, cannot begin with zero) - verify current rules in the AWS VPN docs. Leave null to have AWS generate one, then read it from the downloaded configuration. Never commit a real PSK."
  type        = string
  default     = null
  sensitive   = true
}

variable "vpn_tunnel2_preshared_key" {
  description = "PLACEHOLDER. PSK for tunnel 2. Same constraints as tunnel 1."
  type        = string
  default     = null
  sensitive   = true
}
