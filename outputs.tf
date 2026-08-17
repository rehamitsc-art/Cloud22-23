###############################################################################
# Root outputs
###############################################################################

output "aws_region" {
  description = "Region this stack was deployed into."
  value       = data.aws_region.current.name
}

output "account_id" {
  description = "AWS account ID this stack was deployed into."
  value       = data.aws_caller_identity.current.account_id
}

# --- Networking ---------------------------------------------------------------

output "vpc_id" {
  description = "ID of the VPC."
  value       = module.networking.vpc_id
}

output "vpc_cidr_block" {
  description = "Primary CIDR block of the VPC."
  value       = module.networking.vpc_cidr_block
}

output "public_subnet_ids" {
  description = "IDs of the public subnets."
  value       = module.networking.public_subnet_ids
}

output "private_subnet_ids" {
  description = "IDs of the private subnets."
  value       = module.networking.private_subnet_ids
}

output "nat_gateway_public_ips" {
  description = "Elastic IPs of the NAT Gateways. Give these to partners who need to allow-list your egress."
  value       = module.networking.nat_gateway_public_ips
}

output "availability_zones" {
  description = "AZs this stack spans."
  value       = module.networking.availability_zones
}

# --- Security -----------------------------------------------------------------

output "kms_key_arn" {
  description = "ARN of the customer-managed KMS key used for S3 and CloudWatch Logs encryption."
  value       = module.security.kms_key_arn
}

output "instance_role_arn" {
  description = "ARN of the IAM role assumed by EC2 instances."
  value       = module.security.instance_role_arn
}

output "alb_security_group_id" {
  description = "Security group attached to the load balancer."
  value       = module.security.alb_security_group_id
}

output "app_security_group_id" {
  description = "Security group attached to application instances."
  value       = module.security.app_security_group_id
}

# --- Storage ------------------------------------------------------------------

output "app_bucket_name" {
  description = "Name of the application S3 bucket."
  value       = module.storage.bucket_id
}

output "app_bucket_arn" {
  description = "ARN of the application S3 bucket."
  value       = module.storage.bucket_arn
}

# --- Compute ------------------------------------------------------------------

output "alb_dns_name" {
  description = "Public DNS name of the load balancer. Null when the ALB is disabled."
  value       = module.compute.alb_dns_name
}

output "alb_url" {
  description = "Convenience URL for the load balancer."
  value       = module.compute.alb_url
}

output "autoscaling_group_name" {
  description = "Name of the Auto Scaling Group."
  value       = module.compute.autoscaling_group_name
}

output "app_log_group_name" {
  description = "CloudWatch Logs group receiving application logs."
  value       = module.compute.log_group_name
}

# --- VPN ----------------------------------------------------------------------

output "vpn_connection_id" {
  description = "ID of the site-to-site VPN connection. Null when the VPN is disabled."
  value       = module.vpn.vpn_connection_id
}

output "vpn_tunnel_outside_addresses" {
  description = "Public IPs of the two AWS-side tunnel endpoints. Configure these as peers on your on-premises device."
  value       = module.vpn.tunnel_outside_addresses
}

output "vpn_download_config_command" {
  description = "CLI command that returns the vendor-specific configuration for your VPN device."
  value       = module.vpn.download_config_command
}
