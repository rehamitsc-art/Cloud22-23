###############################################################################
# Root module: wires the five child modules together.
#
# Dependency order (implicit, via variable references):
#   networking -> security -> storage -> compute
#   networking -> vpn
###############################################################################

module "networking" {
  source = "./modules/networking"

  name_prefix                = local.name_prefix
  vpc_cidr                   = var.vpc_cidr
  availability_zones         = local.azs
  public_subnet_cidrs        = local.public_subnet_cidrs
  private_subnet_cidrs       = local.private_subnet_cidrs
  enable_nat_gateway         = var.enable_nat_gateway
  single_nat_gateway         = var.single_nat_gateway
  enable_flow_logs           = var.enable_flow_logs
  enable_interface_endpoints = var.enable_interface_endpoints
  log_retention_days         = var.log_retention_days
}

module "security" {
  source = "./modules/security"

  name_prefix              = local.name_prefix
  vpc_id                   = module.networking.vpc_id
  vpc_cidr                 = var.vpc_cidr
  allowed_ingress_cidrs    = var.allowed_ingress_cidrs
  enable_load_balancer     = var.enable_load_balancer
  kms_deletion_window_days = var.kms_deletion_window_days
}

module "storage" {
  source = "./modules/storage"

  name_prefix                        = local.name_prefix
  kms_key_arn                        = module.security.kms_key_arn
  instance_role_name                 = module.security.instance_role_name
  force_destroy                      = var.s3_force_destroy
  noncurrent_version_expiration_days = var.s3_noncurrent_version_expiration_days
}

module "compute" {
  source = "./modules/compute"

  name_prefix          = local.name_prefix
  enable_compute       = var.enable_compute
  enable_load_balancer = var.enable_load_balancer

  vpc_id             = module.networking.vpc_id
  public_subnet_ids  = module.networking.public_subnet_ids
  private_subnet_ids = module.networking.private_subnet_ids

  alb_security_group_id = module.security.alb_security_group_id
  app_security_group_id = module.security.app_security_group_id
  instance_profile_name = module.security.instance_profile_name
  kms_key_arn           = module.security.kms_key_arn

  instance_type        = var.instance_type
  asg_min_size         = var.asg_min_size
  asg_max_size         = var.asg_max_size
  asg_desired_capacity = var.asg_desired_capacity
  root_volume_size_gb  = var.root_volume_size_gb
  health_check_path    = var.health_check_path
  acm_certificate_arn  = var.acm_certificate_arn
  log_retention_days   = var.log_retention_days
  app_bucket_name      = module.storage.bucket_id
  common_tags          = local.common_tags
}

module "vpn" {
  source = "./modules/vpn"

  name_prefix = local.name_prefix
  enable_vpn  = var.enable_vpn
  vpc_id      = module.networking.vpc_id

  route_table_ids = concat(
    [module.networking.public_route_table_id],
    module.networking.private_route_table_ids
  )

  customer_gateway_ip      = var.vpn_customer_gateway_ip
  customer_gateway_bgp_asn = var.vpn_customer_gateway_bgp_asn
  amazon_side_asn          = var.vpn_amazon_side_asn
  static_routes_only       = var.vpn_static_routes_only
  remote_cidrs             = var.vpn_remote_cidrs
  tunnel1_inside_cidr      = var.vpn_tunnel1_inside_cidr
  tunnel2_inside_cidr      = var.vpn_tunnel2_inside_cidr
  tunnel1_preshared_key    = var.vpn_tunnel1_preshared_key
  tunnel2_preshared_key    = var.vpn_tunnel2_preshared_key
}
