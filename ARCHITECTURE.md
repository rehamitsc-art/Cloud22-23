# Architecture

## Topology

```
                                  +-----------------+
                                  |    Internet     |
                                  +--------+--------+
                                           |
                                  +--------v--------+
                                  | Internet Gateway|
                                  +--------+--------+
                                           |
+------------------------------------------|------------------------------------+
| VPC  10.20.0.0/16                         |                                    |
|                                           |                                    |
|  +----------------------------------------v---------------------------------+  |
|  | PUBLIC TIER           route table: 0.0.0.0/0 -> IGW                      |  |
|  |                                                                          |  |
|  |  +---------------------------+      +---------------------------+        |  |
|  |  | public-a   10.20.0.0/24   |      | public-b   10.20.1.0/24   |        |  |
|  |  |  +---------------------+  |      |  +---------------------+  |        |  |
|  |  |  | NAT Gateway  + EIP  |  |      |  | (NAT #2 only if     |  |        |  |
|  |  |  |                     |  |      |  |  single_nat=false)  |  |        |  |
|  |  |  +---------------------+  |      |  +---------------------+  |        |  |
|  |  |  +---------------------+  |      |  +---------------------+  |        |  |
|  |  |  | ALB node  [alb-sg]  |<-+------+->| ALB node  [alb-sg]  |  |        |  |
|  |  |  +----------+----------+  |      |  +----------+----------+  |        |  |
|  |  +-------------|-------------+      +-------------|-------------+        |  |
|  +----------------|------------------------------------|--------------------+  |
|                   |  HTTP :80   (source = alb-sg only)  |                      |
|  +----------------v------------------------------------v--------------------+  |
|  | PRIVATE TIER          route table: 0.0.0.0/0 -> NAT (per AZ)             |  |
|  |                                                                          |  |
|  |  +---------------------------+      +---------------------------+        |  |
|  |  | private-a  10.20.10.0/24  |      | private-b  10.20.11.0/24  |        |  |
|  |  |  +---------------------+  |      |  +---------------------+  |        |  |
|  |  |  | EC2   [app-sg]      |  |      |  | EC2   [app-sg]      |  |        |  |
|  |  |  |  instance profile   |  |      |  |  instance profile   |  |        |  |
|  |  |  |  IMDSv2 required    |  |      |  |  IMDSv2 required    |  |        |  |
|  |  |  +---------------------+  |      |  +---------------------+  |        |  |
|  |  |       ^  Auto Scaling Group spans both AZs  ^                 |        |  |
|  |  |  +----+----------------+  |      |  +------+--------------+  |        |  |
|  |  |  | VPC endpoints (ENI) |  |      |  | VPC endpoints (ENI) |  |        |  |
|  |  |  |  ssm / ssmmessages  |  |      |  |  ssm / ssmmessages  |  |        |  |
|  |  |  |  ec2messages [vpce] |  |      |  |  ec2messages [vpce] |  |        |  |
|  |  |  +---------------------+  |      |  +---------------------+  |        |  |
|  |  +---------------------------+      +---------------------------+        |  |
|  +--------------------------------------------------------------------------+  |
|                                                                                |
|   S3 Gateway Endpoint --> attached to ALL route tables (no NAT cost for S3)    |
|                                                                                |
|   +----------------------+                                                     |
|   | Virtual Private GW   |<==== IPsec tunnel 1 ====\                           |
|   | (optional)           |<==== IPsec tunnel 2 ====\\                          |
|   +----------------------+                          \\                         |
+-------------------------------------------------------\\------------------------+
                                                          \\
                                            +--------------\\------------+
                                            | Customer Gateway           |
                                            | 203.0.113.10 (placeholder) |
                                            | on-prem 192.168.100.0/24   |
                                            +----------------------------+

  -- Regional services (outside the VPC) ---------------------------------------

  +---------------+  +-----------------+  +---------------+  +------------------+
  | S3 bucket     |  | CloudWatch Logs |  | KMS CMK       |  | Systems Manager  |
  |  SSE-KMS      |  |  /aws/ec2/...   |  |  rotation on  |  |  Session Manager |
  |  versioned    |  |  /aws/vpc/...   |  |               |  |  no SSH keys     |
  |  no public    |  |  KMS encrypted  |  |               |  |                  |
  +---------------+  +-----------------+  +---------------+  +------------------+
```

## Traffic paths

| Path | Route |
|---|---|
| Client to app | Internet -> IGW -> ALB (public subnets) -> target group -> EC2 (private subnets) on `app_port` |
| App to internet | EC2 -> private route table -> NAT Gateway (public subnet) -> IGW |
| App to S3 | EC2 -> S3 gateway endpoint -> S3 (never traverses NAT, no data charge) |
| Operator to app | AWS CLI -> SSM service -> interface endpoint ENI -> SSM Agent on instance |
| App to on-premises | EC2 -> private route table (propagated route) -> VGW -> IPsec tunnel -> customer gateway |

## Design decisions

**Private subnets have no public IPs, and `map_public_ip_on_launch = false` on the
public subnets too.** Nothing in this stack needs an instance-attached public IP.
The ALB and NAT Gateway are the only internet-facing components, and both manage
their own addressing.

**`app_sg` sources ingress from `alb_sg`, not a CIDR.** Referencing a security
group rather than an IP range means the rule stays correct as the ALB scales and
its node IPs change, and it cannot be satisfied by any other traffic that happens
to arrive from the same subnet.

**No SSH, no key pairs, no bastion.** Access is exclusively via Session Manager,
which gives IAM-controlled, logged, auditable shell access with no inbound port
and no long-lived credential. The interface VPC endpoints exist so this works
even with `enable_nat_gateway = false`.

**IMDSv2 is required (`http_tokens = "required"`).** IMDSv1's unauthenticated GET
is the mechanism behind several well-known credential-theft incidents via SSRF.
The hop limit of 1 additionally prevents containers on the host from reaching
metadata.

**Per-AZ private route tables even when sharing one NAT Gateway.** The tables
already exist and point at the shared NAT; flipping `single_nat_gateway` to
`false` then only rewrites the routes rather than restructuring the VPC.

**The default security group is stripped of all rules.** AWS creates it with a
self-referencing allow-all ingress rule. Anything that accidentally lands in it
would otherwise have unrestricted intra-VPC reachability.

**EBS volumes use the AWS-managed key, not the project CMK.** Using a
customer-managed key for ASG-launched volumes requires granting
`AWSServiceRoleForAutoScaling` a KMS grant on that key. That is a real and
supportable configuration, but it is a common cause of silent launch failures, so
this stack keeps the default. See the troubleshooting guide.

**ALB access logging is off.** The S3 bucket policy needed for ALB access logs
uses a different principal in older regions (a regional ELB account ID) than in
newer ones (a service principal). That per-region requirement could not be
verified, so rather than ship a policy that fails in half of AWS, the feature is
documented and left disabled.

## Site-to-site VPN

AWS provisions **two** tunnels for every VPN connection. This is not optional and
not a load-balancing feature - it exists because AWS periodically takes one
endpoint down for maintenance. A device configured with only one tunnel will
experience recurring, unexplained outages.

### Static vs BGP

| | Static routing | BGP |
|---|---|---|
| `static_routes_only` | `true` | `false` |
| Remote prefixes | Declared in `vpn_remote_cidrs` | Learned automatically |
| Failover between tunnels | Manual / slow | Automatic |
| On-prem device requirement | Any IPsec device | Must speak BGP |
| Terraform apply on route change | Required | Not required |

### Variables you must customise before enabling

| Variable | What to put there |
|---|---|
| `vpn_customer_gateway_ip` | The real public IPv4 of your on-prem VPN device |
| `vpn_customer_gateway_bgp_asn` | Your ASN, or any private ASN 64512-65534 |
| `vpn_amazon_side_asn` | A *different* private ASN |
| `vpn_static_routes_only` | `true` unless your device runs BGP |
| `vpn_remote_cidrs` | Your on-prem subnets - must not overlap `vpc_cidr` |
| `vpn_tunnel1/2_inside_cidr` | Leave `null` unless your device requires specific link-local /30s |
| `vpn_tunnel1/2_preshared_key` | Leave `null` and read the AWS-generated key from the downloaded config |

After apply, get the vendor configuration for your device:

```bash
aws ec2 describe-vpn-connections \
  --vpn-connection-ids "$(terraform output -raw vpn_connection_id)" \
  --query 'VpnConnections[0].CustomerGatewayConfiguration' \
  --output text > vpn-config.xml
```

> **Security note:** pre-shared keys are stored in Terraform state in plaintext,
> regardless of the `sensitive` marker. Marking an output sensitive only hides it
> from CLI display. Treat the state bucket as a secrets store: KMS-encrypted,
> versioned, no public access, tightly scoped bucket policy.
