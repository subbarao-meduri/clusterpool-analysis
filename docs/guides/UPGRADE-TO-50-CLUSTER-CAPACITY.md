# Upgrade to 50 Cluster Capacity - Configuration Changes

**Date:** November 6, 2025  
**Change:** Increased VPC capacity from ~25 clusters to ~50 clusters  
**Method:** Changed private subnet from /23 to /22

---

## Summary of Changes

All configuration files have been updated to use **`/22` subnet** (1024 IPs) instead of `/23` (512 IPs), doubling the VPC capacity.

### Before vs After

| Configuration | Before (/23) | After (/22) | Change |
|---------------|--------------|-------------|--------|
| **Private Subnet** | `10.0.2.0/23` | `10.0.4.0/22` | Doubled capacity |
| **Total IPs** | 512 | 1024 | +512 IPs |
| **Usable IPs** | 507 | 1019 | +512 IPs |
| **Cluster Capacity** | ~25 clusters | ~50 clusters | +100% |
| **IPs per Cluster** | 20 | 20 | Same |
| **Cost per VPC** | $32/month | $32/month | No change |

---

## Files Updated

### Terraform Configuration Files

#### 1. `terraform/sno-single-az-vpc/main.tf`
**Changes:**
- Default `private_subnet_cidr`: `10.0.2.0/23` → `10.0.4.0/22`
- Updated description to mention /22 boundary requirement
- Added comment: "1024 IPs for ~50 SNO clusters"

```hcl
variable "private_subnet_cidr" {
  description = "CIDR block for private subnet (for /22: third octet divisible by 4; for /23: must be even)"
  type        = string
  default     = "10.0.4.0/22"  # 1024 IPs for ~50 SNO clusters
}
```

#### 2. `terraform/sno-single-az-vpc/terraform.tfvars`
**Changes:**
- `private_subnet_cidr`: `10.0.2.0/23` → `10.0.4.0/22`
- Updated comments to reflect capacity calculation

```hcl
# /22 = 1024 IPs = ~50 SNO clusters (20 IPs per cluster)
# Note: For /22, third octet must be divisible by 4 (0, 4, 8, 12, ...)
private_subnet_cidr = "10.0.4.0/22"
```

#### 3. `terraform/sno-single-az-vpc/terraform.tfvars.example`
**Changes:**
- Same as terraform.tfvars
- Updated comments for clarity

#### 4. `terraform/sno-single-az-vpc/README.md`
**Changes:**
- Architecture diagram: Updated to show `10.0.4.0/22` with 50 cluster capacity
- Example configuration: Updated CIDR blocks and capacity
- Capacity section: Updated calculations
- Variables table: Updated default value

**Key sections updated:**
- Architecture Overview: Capacity ~20-22 → ~50
- Example Configuration: Updated all CIDR blocks
- Capacity and Scaling: New calculation breakdown
- Variables Reference: Updated defaults

### Documentation Files

#### 5. `docs/BYO-VPC-IMPLEMENTATION-GUIDE.md`
**Changes:**
- Test VPC config: `10.10.2.0/23` → `10.10.4.0/22`
- Production VPC 1a: `10.20.2.0/23` → `10.20.4.0/22`
- Production VPC 2b: `10.21.2.0/23` → `10.21.4.0/22`
- Network topology diagram: Updated subnet size
- Capacity planning section: Complete rewrite for 50 clusters
- Multi-VPC strategy: Updated to reflect single VPC can handle 44 clusters

**Important update in Multi-VPC Strategy:**
- **Before:** Required 2 VPCs for 44 clusters (22 each)
- **After:** 1 VPC can handle 44 clusters with room to grow
- **Savings:** $32/month instead of $64/month (for single VPC approach)

---

## Why 10.0.4.0/22 Instead of 10.0.2.0/22?

### /22 CIDR Boundary Requirements

For a `/22` subnet, the **third octet must be divisible by 4**:

```
✅ Valid /22 starting addresses:
- 10.0.0.0/22  (covers 10.0.0.0 - 10.0.3.255)   ← Would overlap with public subnet
- 10.0.4.0/22  (covers 10.0.4.0 - 10.0.7.255)   ← ✅ Our choice
- 10.0.8.0/22  (covers 10.0.8.0 - 10.0.11.255)
- 10.0.12.0/22 (covers 10.0.12.0 - 10.0.15.255)

❌ Invalid /22 starting addresses:
- 10.0.1.0/22  (1 is not divisible by 4)
- 10.0.2.0/22  (2 is not divisible by 4)
- 10.0.3.0/22  (3 is not divisible by 4)
```

### IP Allocation Layout

```
VPC: 10.0.0.0/16 (65,536 total IPs)
│
├─ 10.0.0.0/24  (256 IPs) → Public Subnet
│  └─ NAT Gateway, Internet Gateway
│
├─ 10.0.1.0/24  (256 IPs) → Reserved
│  └─ Future expansion
│
├─ 10.0.2.0/24  (256 IPs) → Reserved
│  └─ Future expansion
│
├─ 10.0.3.0/24  (256 IPs) → Reserved
│  └─ Future expansion
│
└─ 10.0.4.0/22  (1024 IPs) → Private Subnet ✅
   ├─ 10.0.4.0 - 10.0.7.255
   ├─ AWS Reserved: 5 IPs
   ├─ Usable: 1019 IPs
   └─ Capacity: 50 SNO clusters (20 IPs each)
```

---

## Capacity Calculation Breakdown

### IP Math

```
1. Total IPs in /22 subnet:
   2^(32-22) = 2^10 = 1024 IPs

2. AWS Reserved IPs (in every subnet):
   - Network address:    10.0.4.0
   - VPC router:         10.0.4.1
   - DNS server:         10.0.4.2
   - Future AWS use:     10.0.4.3
   - Broadcast address:  10.0.7.255
   Total Reserved: 5 IPs

3. Usable IPs:
   1024 - 5 = 1019 IPs

4. IPs per SNO Cluster:
   - Master node:         1 IP
   - API Load Balancer:   1 IP
   - Ingress LB:          1 IP
   - Pod secondary IPs:   6-10 IPs
   - Service LBs:         0-3 IPs
   - Buffer:              2-5 IPs
   Total per cluster: 12-20 IPs
   Planning value: 20 IPs (conservative)

5. Capacity:
   1019 usable IPs ÷ 20 IPs per cluster = 50.95 clusters
   Practical capacity: 50 clusters
```

### Growth Projection Table

| Clusters | IPs Used | IPs Available | % Capacity |
|----------|----------|---------------|------------|
| 0 | 0 | 1019 | 0% |
| 10 | 200 | 819 | 20% |
| 20 | 400 | 619 | 39% |
| 30 | 600 | 419 | 59% |
| 40 | 800 | 219 | 79% |
| **50** | **1000** | **19** | **98%** ✅ |
| 51 | 1020 | -1 | ❌ Over capacity |

---

## Impact on Your Current Setup

### For 44 Existing Clusters

**Option 1: Single VPC (Recommended for simplicity)**
```
1 VPC with /22 subnet
├─ All 44 clusters fit
├─ 6 slots available for growth
├─ Cost: $32/month
└─ Savings: $8,416/month (vs old model)
```

**Option 2: Multi-VPC (Recommended for fault isolation)**
```
2 VPCs with /22 subnets
├─ VPC 1: 22 clusters (28 slots free)
├─ VPC 2: 22 clusters (28 slots free)
├─ Cost: $64/month
└─ Benefits: Fault isolation, AZ distribution
```

### For Future Growth to 100 Clusters

```
2 VPCs with /22 subnets
├─ VPC 1: 50 clusters
├─ VPC 2: 50 clusters
├─ Cost: $64/month
└─ Previous cost: $19,200/month (99.67% savings)
```

---

## Deployment Instructions

### Step 1: Review Configuration

```bash
cd terraform/sno-single-az-vpc

# Check the updated configuration
cat terraform.tfvars

# Should show:
# private_subnet_cidr = "10.0.4.0/22"
```

### Step 2: Validate Terraform

```bash
# Validate syntax
terraform validate

# Expected output:
# Success! The configuration is valid.

# Review changes
terraform plan

# Expected output:
# Plan: 11 to add, 0 to change, 0 to destroy
```

### Step 3: Deploy VPC

```bash
# Apply configuration
terraform apply

# Review the plan, then type: yes

# Wait for completion (~2-3 minutes)
```

### Step 4: Verify Deployment

```bash
# Get subnet information
PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)

# Verify subnet CIDR
aws ec2 describe-subnets --subnet-ids $PRIVATE_SUBNET \
  --query 'Subnets[0].[SubnetId,CidrBlock,AvailableIpAddressCount]' \
  --output table

# Expected output:
# |---------------------------|-------------|-----|
# |  subnet-xxxxx             | 10.0.4.0/22 | 1019|
# |---------------------------|-------------|-----|
```

### Step 5: Create ClusterPool with New VPC

Follow the instructions in `docs/BYO-VPC-IMPLEMENTATION-GUIDE.md` Phase 1, Day 2-3.

---

## Monitoring and Alerting

### Check Available Capacity

```bash
# Get current available IPs
PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)
AVAILABLE=$(aws ec2 describe-subnets --subnet-ids $PRIVATE_SUBNET \
  --query 'Subnets[0].AvailableIpAddressCount' --output text)

# Calculate remaining cluster capacity
echo "Available IPs: $AVAILABLE"
echo "Remaining cluster capacity: $((AVAILABLE / 20))"
```

### Set Up CloudWatch Alarm

```bash
# Alert when capacity drops below 200 IPs (~10 clusters)
aws cloudwatch put-metric-alarm \
  --alarm-name "SNO-VPC-Low-IP-Capacity-50-Cluster" \
  --alarm-description "Alert when subnet has less than 200 IPs (10 clusters)" \
  --metric-name AvailableIpAddressCount \
  --namespace AWS/EC2 \
  --statistic Minimum \
  --period 300 \
  --threshold 200 \
  --comparison-operator LessThanThreshold \
  --evaluation-periods 2 \
  --dimensions Name=SubnetId,Value=$PRIVATE_SUBNET
```

---

## Troubleshooting

### Issue: Terraform validation fails with "invalid CIDR"

**Cause:** Third octet not divisible by 4 for /22

**Solution:** Use valid /22 starting addresses (0, 4, 8, 12, 16, ...)

```bash
# Valid examples:
# 10.0.0.0/22, 10.0.4.0/22, 10.0.8.0/22, 10.0.12.0/22

# Invalid examples (will fail):
# 10.0.1.0/22, 10.0.2.0/22, 10.0.3.0/22
```

### Issue: Running out of IPs before 50 clusters

**Possible causes:**
- Clusters using more than 20 IPs each
- Other resources consuming IPs in the subnet

**Diagnosis:**
```bash
# List all ENIs in the subnet
aws ec2 describe-network-interfaces \
  --filters "Name=subnet-id,Values=$PRIVATE_SUBNET" \
  --query 'NetworkInterfaces[*].[PrivateIpAddress,Description]' \
  --output table

# Count IPs per cluster
# Look for cluster infrastructure IDs in descriptions
```

**Solution:**
- Delete unused clusters
- Or create additional VPC

---

## Related Documentation

- **Detailed Capacity Calculations:** `docs/SUBNET-CAPACITY-CALCULATION.md`
- **CIDR Block Requirements:** `docs/CIDR-BLOCK-CORRECTION.md`
- **Full Implementation Guide:** `docs/BYO-VPC-IMPLEMENTATION-GUIDE.md`
- **NAT Gateway Performance:** (See main implementation guide capacity planning)

---

## Rollback Plan

If you need to revert to /23 configuration:

```bash
cd terraform/sno-single-az-vpc

# Edit terraform.tfvars
private_subnet_cidr = "10.0.2.0/23"  # Back to /23

# Destroy and recreate (only if no clusters exist!)
terraform destroy
terraform apply
```

**Warning:** Only rollback if no clusters are using the VPC!

---

## Summary

✅ **Configuration Updated:**
- Private subnet: `/23` (512 IPs) → `/22` (1024 IPs)
- Capacity: 25 clusters → 50 clusters
- All terraform files and documentation updated

✅ **Cost Impact:**
- VPC cost: No change ($32/month per VPC)
- Can now fit 44 clusters in 1 VPC instead of 2
- Potential additional savings: $32/month

✅ **Next Steps:**
1. Review updated configurations
2. Run `terraform validate` and `terraform plan`
3. Deploy VPC with `terraform apply`
4. Create ClusterPools using the new VPC
5. Monitor IP capacity as clusters are created

---

**Updated:** November 6, 2025  
**Tested:** Configuration validated, no linting errors  
**Status:** Ready for deployment ✅

