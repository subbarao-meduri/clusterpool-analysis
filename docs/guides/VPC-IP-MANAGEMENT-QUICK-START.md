# VPC IP Management - Quick Start Guide

**Date:** November 6, 2025  
**Purpose:** Quick reference for managing BYO VPC IP resources

---

## Daily Operations

### Check VPC Capacity

```bash
cd scripts/
./monitor-vpc-capacity.sh
```

**When to run:** Daily or before adding new clusters  
**Time:** < 30 seconds  
**Output:** IP usage, cluster capacity, orphaned resource count

### Check for Orphaned Resources

```bash
cd scripts/
./check-orphaned-resources.sh
```

**When to run:** After deleting clusters or weekly  
**Time:** 1-2 minutes  
**Output:** List of resources from deleted clusters

### Full Health Check

```bash
cd scripts/
./daily-vpc-health-check.sh
```

**When to run:** Daily (can be scheduled via cron)  
**Time:** 2-3 minutes  
**Output:** Comprehensive report with recommendations

---

## Problem Resolution

### Scenario 1: IP Capacity Warning

**Alert:** "VPC at 85% capacity"

```bash
# 1. Check current usage
./monitor-vpc-capacity.sh

# 2. Look for orphaned resources
./check-orphaned-resources.sh

# 3. If orphans found, clean them up
./cleanup-leaked-vpc-resources.sh --infra-id <infra-id> --dry-run  # Preview
./cleanup-leaked-vpc-resources.sh --infra-id <infra-id>  # Execute

# 4. If still at capacity, create new VPC
cd ../terraform/sno-single-az-vpc
# Edit terraform.tfvars with new CIDR (10.1.0.0/16, 10.2.0.0/16, etc.)
terraform apply
```

### Scenario 2: Orphaned Resources Found

**Alert:** "Found 3 orphaned clusters"

```bash
# 1. Identify orphans
./check-orphaned-resources.sh

# Sample output:
# ⚠️  ORPHANED: sno-4xlarge-420-abc123-xyz45
#    ENI: eni-xxx (available)
#    ClusterDeployment: NOT FOUND

# 2. Preview cleanup (safe)
./cleanup-leaked-vpc-resources.sh \
  --infra-id sno-4xlarge-420-abc123-xyz45 \
  --dry-run

# 3. Execute cleanup (with confirmation)
./cleanup-leaked-vpc-resources.sh \
  --infra-id sno-4xlarge-420-abc123-xyz45

# 4. Verify cleanup
./check-orphaned-resources.sh
```

### Scenario 3: Failed Cluster Deprovision

**Symptom:** ClusterDeployment deleted but resources remain

```bash
# 1. Get the infrastructure ID
INFRA_ID="sno-4xlarge-420-abc123-xyz45"

# 2. Check what resources remain
./check-orphaned-resources.sh | grep $INFRA_ID

# 3. Option A: Use the cleanup script
./cleanup-leaked-vpc-resources.sh --infra-id $INFRA_ID

# 4. Option B: Use hiveutil (if available)
export AWS_REGION=us-east-1
export AWS_ACCESS_KEY_ID="..."
export AWS_SECRET_ACCESS_KEY="..."
hiveutil aws-tag-deprovision --region $AWS_REGION $INFRA_ID
```

---

## Scheduled Monitoring

### Setup Daily Health Check Email

```bash
# Edit crontab
crontab -e

# Add daily health check at 9 AM
0 9 * * * /path/to/scripts/daily-vpc-health-check.sh --email team@example.com
```

### Setup Capacity Alerts

```bash
# Edit crontab
crontab -e

# Check capacity every 6 hours, alert if > 80%
0 */6 * * * /path/to/scripts/monitor-vpc-capacity.sh --threshold 80 || \
  echo "VPC capacity warning" | mail -s "VPC Alert" ops@example.com
```

---

## Common Commands

### Environment Setup

```bash
# Set your VPC subnet and region
export VPC_PRIVATE_SUBNET="subnet-xxxxxxxxxxxxxxxxx"  # Your actual subnet ID
export AWS_REGION="us-east-1"
export KUBECONFIG="~/path/to/your/kubeconfig"

# All scripts will use these defaults
```

### Quick Checks

```bash
# How many IPs are available?
./monitor-vpc-capacity.sh | grep "Available IPs"

# How many clusters can I add?
./monitor-vpc-capacity.sh | grep "Remaining:"

# Are there any orphaned resources?
./check-orphaned-resources.sh --help  # Returns 1 if orphans found, 0 if clean
if [ $? -eq 1 ]; then echo "Orphans found"; fi
```

### Batch Operations

```bash
# Check multiple subnets
for subnet in subnet-abc123 subnet-def456 subnet-ghi789; do
  echo "=== Checking $subnet ==="
  ./monitor-vpc-capacity.sh --subnet $subnet
  echo ""
done

# Clean up multiple orphaned clusters
for infra_id in sno-420-abc123 sno-420-def456; do
  ./cleanup-leaked-vpc-resources.sh --infra-id $infra_id --force
done
```

---

## Thresholds and Alerts

### Capacity Thresholds

| % Used | Status | Action |
|--------|--------|--------|
| < 70% | ✅ Healthy | No action needed |
| 70-80% | ⚠️ Warning | Plan for expansion |
| 80-90% | 🟠 High | Create new VPC soon |
| > 90% | 🔴 Critical | Stop provisioning, expand immediately |

### IP Counts

| Available IPs | Cluster Capacity | Action |
|---------------|------------------|--------|
| > 400 | 20+ clusters | Normal operations |
| 200-400 | 10-20 clusters | Monitor closely |
| 100-200 | 5-10 clusters | Prepare new VPC |
| < 100 | < 5 clusters | Emergency: Expand now! |

---

## Troubleshooting

### Script Returns "ERROR: Failed to get subnet information"

**Cause:** Invalid subnet ID or AWS credentials

```bash
# Verify subnet exists
aws ec2 describe-subnets --subnet-ids subnet-abc123 --region us-east-1

# Check AWS credentials
aws sts get-caller-identity
```

### Script Returns "Cannot connect to Kubernetes cluster"

**Cause:** Invalid or missing KUBECONFIG

```bash
# Verify kubeconfig
export KUBECONFIG=~/path/to/your/kubeconfig
kubectl cluster-info

# Test access to namespace
kubectl get clusterpool -n your-namespace
```

### Cleanup Script Says "ClusterDeployment still exists"

**Cause:** Cluster is active in Hive, should use normal delete

```bash
# Use Hive to delete instead
kubectl delete clusterdeployment <cluster-name> -n <namespace>

# Wait for Hive to clean up (5-10 minutes)
# Then run check-orphaned-resources.sh to verify
```

---

## Best Practices

### DO ✅

- Run health check daily
- Use `--dry-run` before cleanup
- Monitor capacity weekly
- Clean up orphans promptly
- Schedule automated monitoring
- Keep terraform state backed up

### DON'T ❌

- Delete VPC while clusters exist
- Use `--force` cleanup without verification
- Ignore capacity warnings
- Clean up resources for active clusters
- Run cleanup scripts in parallel
- Forget to verify after cleanup

---

## Quick Reference Card

```bash
# Daily operations
./monitor-vpc-capacity.sh              # Check capacity
./check-orphaned-resources.sh          # Find orphans
./daily-vpc-health-check.sh --email you@example.com  # Full report

# Problem resolution
./cleanup-leaked-vpc-resources.sh --infra-id <id> --dry-run  # Preview
./cleanup-leaked-vpc-resources.sh --infra-id <id>  # Cleanup

# Get help
./monitor-vpc-capacity.sh --help
./check-orphaned-resources.sh --help
./cleanup-leaked-vpc-resources.sh --help
./daily-vpc-health-check.sh --help
```

---

## Integration with Existing Tools

### Use with Terraform

```bash
# After creating VPC
cd terraform/sno-single-az-vpc
source vpc-info.sh

# Check new VPC capacity
../scripts/monitor-vpc-capacity.sh \
  --subnet $PRIVATE_SUBNET \
  --region us-east-1
```

### Use with Hive

```bash
# Before creating ClusterPool
./monitor-vpc-capacity.sh  # Ensure capacity

# After deleting ClusterPool
sleep 600  # Wait 10 minutes
./check-orphaned-resources.sh  # Verify cleanup
```

### Use with Monitoring Systems

```bash
# Prometheus/Alertmanager
./monitor-vpc-capacity.sh --threshold 80
EXIT_CODE=$?
# Export EXIT_CODE as metric

# Slack notifications
./daily-vpc-health-check.sh | \
  grep -E "CRITICAL|WARNING" | \
  slack-cli send --channel "#ops"
```

---

## Script Locations

All scripts are in the `scripts/` directory:

```
scripts/
├── monitor-vpc-capacity.sh           # IP capacity monitoring
├── check-orphaned-resources.sh       # Orphan detection
├── cleanup-leaked-vpc-resources.sh   # Resource cleanup
├── daily-vpc-health-check.sh         # Comprehensive health check
└── README.md                         # Detailed documentation
```

---

## Getting Help

### Script Help

```bash
# All scripts have --help
./monitor-vpc-capacity.sh --help
./check-orphaned-resources.sh --help
./cleanup-leaked-vpc-resources.sh --help
./daily-vpc-health-check.sh --help
```

### Documentation

- **Full Guide:** `docs/BYO-VPC-IMPLEMENTATION-GUIDE.md`
- **Script Details:** `scripts/README.md`
- **Capacity Calculation:** `docs/SUBNET-CAPACITY-CALCULATION.md`
- **This Quick Start:** `docs/VPC-IP-MANAGEMENT-QUICK-START.md`

---

**Created:** November 6, 2025  
**Version:** 1.0  
**Status:** Production Ready

