# Single-AZ VPC Terraform Module for SNO Clusters

This Terraform module creates an optimized single-AZ VPC designed for hosting multiple Single Node OpenShift (SNO) clusters.

---

## Quick Summary

**Problem:** Default OpenShift installer creates multi-AZ VPCs with 6 NAT Gateways and EIPs per cluster, wasting ~$192/month per SNO cluster.

**Solution:** Pre-create a shared single-AZ VPC with 1 NAT Gateway that multiple SNO clusters can use.

**Savings:** 99% reduction in NAT Gateway costs ($8,448/month → $64/month for 44 clusters)

---

## Architecture Overview

```
Shared VPC (10.0.0.0/16)
├─ 1 NAT Gateway → 1 EIP (shared outbound traffic)
├─ Public Subnet (10.0.0.0/24)
├─ Private Subnet (10.0.4.0/22)
└─ Capacity: ~50 SNO clusters

Each SNO cluster gets:
✅ Own unique EIP for API/Console (inbound traffic)
✅ Own unique DNS records
✅ Shared NAT Gateway (outbound traffic)
```

**Key Point:** Clusters share outbound internet access (NAT Gateway) but maintain separate inbound endpoints (API/Console).

---

## Resources Created

This module creates the following AWS resources:

1. **VPC** with specified CIDR block
2. **Internet Gateway** for public internet access
3. **Public Subnet** for NAT Gateway and load balancers
4. **Private Subnet** for SNO cluster nodes
5. **NAT Gateway** with 1 Elastic IP (shared by all clusters)
6. **Route Tables** with appropriate routing rules
7. **Tags** for resource management

**Monthly Cost:** ~$32 per VPC (NAT Gateway + data processing)

---

## Quick Start

### 1. Configure Variables

```bash
cd terraform/sno-single-az-vpc
cp terraform.tfvars.example terraform.tfvars
vi terraform.tfvars
```

**Example Configuration:**
```hcl
aws_region          = "us-east-1"
availability_zone   = "us-east-1a"
vpc_name            = "sno-prod-vpc-us-east-1a"
vpc_cidr            = "10.0.0.0/16"
public_subnet_cidr  = "10.0.0.0/24"
private_subnet_cidr = "10.0.4.0/22"  # 1024 IPs for ~50 SNO clusters

tags = {
  ManagedBy   = "Terraform"
  Purpose     = "SNO-Production"
  Environment = "your-account"
  Capacity    = "50-clusters"
}
```

### 2. Deploy VPC

```bash
terraform init
terraform plan
terraform apply
```

### 3. Get Subnet IDs for Hive

```bash
# Display all outputs
terraform output

# Get subnet IDs for install-config
PUBLIC_SUBNET=$(terraform output -raw public_subnet_id)
PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)

echo "Use these in your install-config secret:"
echo "  - ${PUBLIC_SUBNET}"
echo "  - ${PRIVATE_SUBNET}"
```

---

## Outputs

| Output | Description | Use Case |
|--------|-------------|----------|
| `vpc_id` | VPC identifier | AWS console lookup |
| `vpc_cidr` | VPC CIDR block | install-config machineNetwork |
| `public_subnet_id` | Public subnet ID | install-config subnets |
| `private_subnet_id` | Private subnet ID | install-config subnets |
| `nat_gateway_id` | NAT Gateway ID | Troubleshooting |
| `elastic_ip` | NAT Gateway EIP | Allowlist configuration |

---

## Integration with Hive ClusterPools

After creating the VPC, update your Hive install-config secret to reference the new subnets:

```yaml
platform:
  aws:
    region: us-east-1
    subnets:
      - subnet-xxx  # ← terraform output public_subnet_id
      - subnet-yyy  # ← terraform output private_subnet_id
```

**Important:** The `machineNetwork.cidr` in install-config must match the VPC CIDR.

---

## Capacity and Scaling

- **Single VPC Capacity:** ~50 SNO clusters (with 10.0.4.0/22 private subnet - 1024 IPs)
- **IP Usage:** 20 IPs per SNO cluster (conservative planning)
- **Calculation:** 1019 usable IPs ÷ 20 = 50 clusters
- **For 100+ clusters:** Create additional VPCs in different AZs
- **Monitor IP usage:** Check `AvailableIpAddressCount` in subnet

```bash
aws ec2 describe-subnets --subnet-ids $(terraform output -raw private_subnet_id) \
  --query 'Subnets[0].AvailableIpAddressCount'
```

---

## 📖 Complete Documentation

For detailed implementation instructions, troubleshooting, and migration steps, see:

**[BYO VPC Implementation Guide](../../docs/BYO-VPC-IMPLEMENTATION-GUIDE.md)**

This comprehensive guide includes:
- ✅ Step-by-step implementation (Phases 1-3)
- ✅ Architecture diagrams and DNS resolution
- ✅ Capacity planning and monitoring
- ✅ Complete troubleshooting guide
- ✅ Rollback procedures
- ✅ Verification and validation steps

---

## Variables Reference

| Variable | Description | Default | Required |
|----------|-------------|---------|----------|
| `aws_region` | AWS region | `us-east-1` | No |
| `availability_zone` | Single AZ for VPC | `us-east-1a` | No |
| `vpc_name` | Name for the VPC | `sno-shared-vpc` | No |
| `vpc_cidr` | VPC CIDR block | `10.0.0.0/16` | No |
| `public_subnet_cidr` | Public subnet CIDR | `10.0.0.0/24` | No |
| `private_subnet_cidr` | Private subnet CIDR (for /22: divisible by 4) | `10.0.4.0/22` | No |
| `tags` | Additional tags | `{}` | No |

---

## Verification Commands

```bash
# Check VPC resources
VPC_ID=$(terraform output -raw vpc_id)

# Count NAT Gateways (should be 1)
aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=${VPC_ID}" \
  --query 'length(NatGateways[?State==`available`])'

# Count subnets (should be 2)
aws ec2 describe-subnets --filter "Name=vpc-id,Values=${VPC_ID}" \
  --query 'length(Subnets)'

# Get NAT Gateway EIP
aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=${VPC_ID}" \
  --query 'NatGateways[0].NatGatewayAddresses[0].PublicIp' --output text
```

---

## Cleanup

⚠️ **WARNING:** Only destroy VPC after deleting all clusters using it!

```bash
# List clusters using this VPC
PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)
aws ec2 describe-instances --region us-east-1 \
  --filters "Name=subnet-id,Values=${PRIVATE_SUBNET}" "Name=instance-state-name,Values=running" \
  --query 'Reservations[*].Instances[*].[InstanceId,Tags[?Key==`Name`].Value|[0]]' \
  --output table

# If empty, safe to destroy
terraform destroy
```

---

## Support

- **Implementation Guide:** [docs/BYO-VPC-IMPLEMENTATION-GUIDE.md](../../docs/BYO-VPC-IMPLEMENTATION-GUIDE.md)
- **Cost Analysis:** [docs/SNO-ELASTIC-IP-WASTE-ANALYSIS.md](../../docs/SNO-ELASTIC-IP-WASTE-ANALYSIS.md)
- **Issues:** Check troubleshooting section in implementation guide

---

**Last Updated:** November 6, 2025  
**Version:** 1.0  
**Status:** Production Ready

