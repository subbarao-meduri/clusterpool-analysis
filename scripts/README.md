# Hive AWS Resource Management Scripts

This directory contains scripts for managing AWS resources related to Hive cluster deployments.

## Scripts

### VPC IP Management Scripts

#### monitor-vpc-capacity.sh

Monitor IP capacity usage in BYO VPC for SNO clusters.

**Features:**
- ✅ Real-time IP capacity monitoring
- ✅ Cluster capacity calculation
- ✅ Orphaned resource detection
- ✅ Configurable alerting thresholds
- ✅ Color-coded status output

**Usage:**
```bash
# Basic usage (uses defaults)
./monitor-vpc-capacity.sh

# Specify subnet and region
./monitor-vpc-capacity.sh --subnet subnet-abc123 --region us-west-2

# Set custom alert threshold
./monitor-vpc-capacity.sh --threshold 90

# Use environment variables
export VPC_PRIVATE_SUBNET=subnet-abc123
export AWS_REGION=us-east-1
./monitor-vpc-capacity.sh
```

**Output Example:**
```
====================================================== 
VPC IP Capacity Monitor
======================================================
Date: Wed Nov  6 21:00:00 UTC 2025
Region: us-east-1
Subnet: subnet-xxxxxxxxxxxxxxxxx

======================================================
Subnet Information
======================================================
VPC ID:           vpc-xxxxxxxxxxxxxxxxx
Subnet CIDR:      10.0.4.0/22
Total IPs:        1024
AWS Reserved:     5
Usable IPs:       1019

======================================================
Current Usage
======================================================
Used IPs:         200
Available IPs:    819
Capacity:         19.63%

======================================================
Cluster Capacity (@ 20 IPs/cluster)
======================================================
Current Clusters: ~10
Max Capacity:     ~50 clusters
Remaining:        ~40 clusters

======================================================
Status: ✅ HEALTHY
======================================================
```

**Exit Codes:**
- `0` - Normal capacity
- `1` - Above threshold or warnings
- `2` - Critical capacity issues

---

#### check-orphaned-resources.sh

Identify AWS resources from deleted clusters that weren't properly cleaned up.

**Features:**
- ✅ Scans for orphaned cluster resources
- ✅ Cross-references with Hive ClusterDeployments
- ✅ Detailed resource inventory
- ✅ Safe read-only operation
- ✅ Actionable cleanup recommendations

**Usage:**
```bash
# Basic usage
./check-orphaned-resources.sh

# Specify subnet and region
./check-orphaned-resources.sh --subnet subnet-abc123 --region us-west-2

# Use custom kubeconfig
./check-orphaned-resources.sh --kubeconfig /path/to/kubeconfig
```

**What It Checks:**
- Network Interfaces (ENIs)
- Elastic IPs
- Load Balancers
- EC2 Instances
- Security Groups
- EBS Volumes

**Output Example:**
```
======================================================
Orphaned Resource Check
======================================================
✅ Connected to Kubernetes cluster
Found 49 active ClusterDeployments

Found 15 network interfaces in subnet
Found 3 ENIs with kubernetes.io/cluster tags

======================================================
Analyzing Cluster Resources
======================================================

✅ ACTIVE: sno-4xlarge-419-abc123-xyz45
   ENI: eni-0123456789abcdef0 (in-use)
   IP: 10.0.4.25

⚠️  ORPHANED: sno-4xlarge-420-old123-xyz99
   ENI: eni-9876543210fedcba9 (available)
   IP: 10.0.4.88
   Description: ELB app/...
   ClusterDeployment: NOT FOUND

======================================================
Summary
======================================================
Total cluster-tagged ENIs: 3
Active clusters: 2
Orphaned clusters: 1

======================================================
⚠️  ACTION REQUIRED
======================================================
To clean up orphaned resources, run:
  ./cleanup-leaked-vpc-resources.sh --infra-id sno-4xlarge-420-old123-xyz99
```

**Exit Codes:**
- `0` - No orphaned resources
- `1` - Orphaned resources found
- `2` - Errors occurred

---

#### cleanup-leaked-vpc-resources.sh

Clean up AWS resources from failed cluster deprovisions.

**Features:**
- ✅ Safe dry-run mode (preview changes)
- ✅ Interactive confirmation prompts
- ✅ Comprehensive resource cleanup
- ✅ Detailed progress reporting
- ✅ Validates cluster is deleted in Hive

**Usage:**
```bash
# Dry run (safe - shows what would be deleted)
./cleanup-leaked-vpc-resources.sh \
  --infra-id sno-4xlarge-420-abc123-xyz45 \
  --dry-run

# Interactive cleanup (prompts for confirmation)
./cleanup-leaked-vpc-resources.sh \
  --infra-id sno-4xlarge-420-abc123-xyz45 \
  --region us-east-1

# Automatic cleanup (no prompts - use with caution!)
./cleanup-leaked-vpc-resources.sh \
  --infra-id sno-4xlarge-420-abc123-xyz45 \
  --force
```

**What It Cleans:**
1. EC2 Instances (terminates)
2. Load Balancers (deletes)
3. Elastic IPs (releases)
4. Network Interfaces (deletes)
5. EBS Volumes (deletes)
6. Security Groups (deletes)

**Safety Features:**
- ✅ Checks if ClusterDeployment still exists (aborts if found)
- ✅ Dry-run mode for preview
- ✅ Interactive confirmation
- ✅ Detailed logging
- ✅ Retry-friendly (can rerun if partial failure)

**Exit Codes:**
- `0` - All resources cleaned up
- `1` - User cancelled or partial failure
- `2` - Invalid parameters or cluster still active

---

#### daily-vpc-health-check.sh

Comprehensive daily health check for BYO VPC infrastructure.

**Features:**
- ✅ Runs all monitoring checks
- ✅ Consolidated reporting
- ✅ Email notifications (optional)
- ✅ Cron-friendly
- ✅ Actionable recommendations

**Usage:**
```bash
# Run manually
./daily-vpc-health-check.sh

# With email report
./daily-vpc-health-check.sh --email team@example.com

# Custom subnet/region
./daily-vpc-health-check.sh \
  --subnet subnet-abc123 \
  --region us-west-2 \
  --email ops@example.com
```

**Scheduled Execution:**
```bash
# Add to crontab for daily 9 AM reports
crontab -e

# Add this line:
0 9 * * * /path/to/daily-vpc-health-check.sh --email team@example.com
```

**Health Checks Performed:**
1. VPC IP capacity monitoring
2. Orphaned resource detection
3. ClusterPool status review
4. Recent deprovision failure check

**Output Format:**
```
============================================================
VPC Health Check Report
============================================================
Date: Wed Nov  6 09:00:00 UTC 2025

[1/4] Checking VPC IP Capacity
✅ 19.63% capacity used

[2/4] Checking for Orphaned Resources
⚠️  Found 1 orphaned cluster

[3/4] Checking ClusterPool Status
✅ All pools healthy

[4/4] Checking for Recent Deprovision Failures
✅ No failed deprovisions

============================================================
Health Check Summary
============================================================
⚠️  STATUS: WARNING
Warnings: 1

Recommendations:
  - Review warnings in detail
  - Clean up orphaned resources
```

**Exit Codes:**
- `0` - All checks passed
- `1` - Warnings detected
- `2` - Critical issues found

---

### Credential Management Scripts

#### refresh-all-pool-credentials.sh

Automated tool for refreshing AWS credentials for all ClusterDeployments in Hive ClusterPools.

#### Features
- ✅ Automatically downloads official Hive refresh script
- ✅ Refreshes credentials for all pools in acm-observability-usa namespace
- ✅ Non-disruptive (zero downtime for running clusters)
- ✅ Detailed progress reporting
- ✅ Error handling and summary statistics

#### When to Use

Run this script when:
- AWS credentials have been rotated
- ClusterDeployments have stale credentials
- Cluster hibernation/deprovisioning operations fail due to credential issues
- Recommended: Quarterly maintenance

#### Prerequisites

```bash
# Required tools
kubectl      # Kubernetes CLI with access to Hive cluster
curl         # For downloading Hive script
```

#### Quick Start

```bash
# Ensure kubeconfig is set
export KUBECONFIG=~/path/to/your/kubeconfig

# Run the script
cd scripts/
./refresh-all-pool-credentials.sh
```

#### What It Does

1. Downloads [Hive's refresh-clusterpool-creds.sh](https://github.com/openshift/hive/blob/master/hack/refresh-clusterpool-creds.sh) if not present
2. Connects to Kubernetes cluster
3. For each ClusterPool:
   - Finds all ClusterDeployments belonging to that pool
   - Copies the pool's current AWS credentials to each ClusterDeployment's secret
4. Reports success/failure statistics

#### Pools Processed

The script refreshes credentials for these pools:
- `ocp-419` (multi-node clusters)
- `sno-419` (single-node 4.19)
- `sno-420` (single-node 4.20)
- `sno-4xlarge-418` (single-node 4xlarge 4.18)
- `sno-4xlarge-419` (single-node 4xlarge 4.19)
- `sno-4xlarge-420` (single-node 4xlarge 4.20)

#### Output Example

```
======================================================
🔐 Refreshing Credentials for All ClusterPools
======================================================

Namespace: acm-observability-usa
Pools to refresh: 6

📥 Downloading Hive refresh script...
✅ Downloaded refresh-clusterpool-creds.sh

Using kubeconfig: /Users/username/.kube/config
✅ Connected to cluster

======================================================
Processing Pools...
======================================================

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
🔄 Processing Pool: sno-4xlarge-419
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Clusters in pool: 19
Running: ./refresh-clusterpool-creds.sh acm-observability-usa sno-4xlarge-419

Refreshing creds for ClusterDeployment sno-4xlarge-419-2qfkh/sno-4xlarge-419-2qfkh... 
secret/sno-4xlarge-419-2qfkh-aws-creds patched
...

✅ SUCCESS: Refreshed 19 clusters in pool sno-4xlarge-419

======================================================
📊 FINAL SUMMARY
======================================================

Total Pools Processed: 6
✅ Successfully Refreshed: 6 pools
❌ Failed: 0 pools
📦 Total Clusters Refreshed: 49

🎉 All pools refreshed successfully!
```

#### Usage with Individual Pools

If you only need to refresh specific pools, use the Hive script directly:

```bash
# Download the script
curl -O https://raw.githubusercontent.com/openshift/hive/master/hack/refresh-clusterpool-creds.sh
chmod +x refresh-clusterpool-creds.sh

# Refresh a single pool
./refresh-clusterpool-creds.sh acm-observability-usa sno-4xlarge-419
```

#### Impact Assessment

Before running, check which clusters need refreshing:

```bash
# See the detailed analysis report
cat ../docs/CREDENTIAL-REFRESH-NEEDED-REPORT.md

# The report shows:
# - Which clusters need credential refresh
# - Breakdown by pool
# - Priority order for refresh
```

#### Safety Features

1. **Non-disruptive**: Running clusters experience zero downtime
2. **Read-only download**: Only downloads official Hive script
3. **No deletion**: Only updates existing credential secrets
4. **Kubernetes RBAC**: Respects existing Kubernetes permissions
5. **Automatic verification**: Checks cluster connectivity before proceeding

#### Expected Duration

- **Per pool**: 1-3 minutes
- **Total (all 6 pools)**: 10-15 minutes
- **Impact**: No cluster downtime

#### Troubleshooting

**Issue**: `Cannot connect to Kubernetes cluster`
```bash
# Verify kubeconfig
export KUBECONFIG=~/path/to/your/kubeconfig
kubectl get clusterpool -n acm-observability-usa

# Check permissions
kubectl auth can-i patch secret -n acm-observability-usa
```

**Issue**: `Pool not found`
```bash
# This is expected if pool was recently deleted
# The script will skip it automatically
```

**Issue**: `curl: command not found`
```bash
# Install curl
brew install curl  # macOS
apt-get install curl  # Debian/Ubuntu
yum install curl  # RHEL/CentOS
```

#### Related Documentation

- [Credential Refresh Analysis Report](../docs/CREDENTIAL-REFRESH-NEEDED-REPORT.md) - Detailed analysis of which clusters need refresh
- [Hive refresh-clusterpool-creds.sh](https://github.com/openshift/hive/blob/master/hack/refresh-clusterpool-creds.sh) - Official Hive script

---

### cleanup-leaked-aws-resources.sh

Automated tool for detecting and cleaning up leaked AWS resources from failed Hive cluster deprovisions.

#### Features
- ✅ Multi-region support (parameterized)
- ✅ Automatic leak detection
- ✅ Safe dry-run mode
- ✅ Interactive and automatic cleanup modes
- ✅ Kubernetes secret integration
- ✅ Comprehensive reporting

#### Prerequisites

```bash
# Required tools
aws          # AWS CLI
kubectl      # Kubernetes CLI  
hiveutil     # Hive utility (from Hive repository)
jq           # JSON processor
bc           # Basic calculator
```

#### Quick Start

**1. Detect leaks without cleanup (recommended first step)**:
```bash
./cleanup-leaked-aws-resources.sh \
  --region us-east-1 \
  --dry-run \
  --kubeconfig ~/path/to/kubeconfig \
  --secret your-aws-secret-name \
  --secret-namespace your-namespace
```

**2. Cleanup with confirmation prompts**:
```bash
./cleanup-leaked-aws-resources.sh \
  --region us-east-1 \
  --kubeconfig ~/path/to/kubeconfig \
  --secret your-aws-secret-name \
  --secret-namespace your-namespace
```

**3. Automatic cleanup (no prompts)**:
```bash
./cleanup-leaked-aws-resources.sh \
  --region us-east-1 \
  --auto-cleanup \
  --kubeconfig ~/path/to/kubeconfig \
  --secret your-aws-secret-name
```

**4. Using environment variables for AWS credentials**:
```bash
export AWS_ACCESS_KEY_ID="your-access-key"
export AWS_SECRET_ACCESS_KEY="your-secret-key"

./cleanup-leaked-aws-resources.sh \
  --region us-east-1 \
  --dry-run
```

#### Usage

```
./cleanup-leaked-aws-resources.sh [OPTIONS]

Required:
  --region REGION              AWS region to scan (e.g., us-east-1, us-east-2)

Optional:
  --dry-run                    Only detect leaks, don't clean up
  --auto-cleanup               Automatically cleanup without prompting
  --kubeconfig PATH            Path to kubeconfig file
  --secret NAME                Kubernetes secret name for AWS credentials
  --secret-namespace NAMESPACE Kubernetes namespace for secret (default: acm-observability-usa)
  --help                       Show help message
```

#### What It Detects

The script identifies leaked clusters by finding:
- ✅ VPCs with `kubernetes.io/cluster/*` tags
- ❌ No EC2 instances (running, stopped, or terminated)
- ❌ Not found in Hive's ClusterDeployment resources
- ✅ Still have NAT Gateways or Elastic IPs allocated

#### What It Cleans

When cleanup is executed, `hiveutil` removes:
- Elastic IPs
- NAT Gateways
- Network Interfaces
- Load Balancers (NLB and CLB)
- VPC Endpoints
- Route Tables
- Subnets
- Security Groups
- Internet Gateways
- VPC
- DHCP Options
- IAM Roles and Instance Profiles
- Route53 DNS Records

#### Output Example

```
╔═══════════════════════════════════════════════════════╗
║  AWS Resource Leak Detection and Cleanup Tool        ║
║  For Hive Cluster Deployments                         ║
╚═══════════════════════════════════════════════════════╝

[INFO] Checking prerequisites...
[SUCCESS] All prerequisites met
[INFO] Setting up AWS credentials...
[SUCCESS] Authenticated to AWS account: 123456789012

=== Elastic IP Usage ===
Total EIPs: 300 / 300 (100.00%)
Associated: 294
Unassociated: 6

[WARNING] EIP usage is at or above 90% of quota!
[WARNING] Found 6 unassociated EIPs (potential leaks)

[INFO] Scanning for leaked clusters in us-east-1...
[WARNING] Leaked cluster found: example-cluster-01-abc123
  VPC: vpc-xxxxxxxxxxxxxxxxx
  Instances: 0
  NAT Gateways: 0
  EIPs: 5

[WARNING] Found 5 leaked cluster(s) in us-east-1

[INFO] Cleaning up cluster: example-cluster-01-abc123
[INFO] Running hiveutil deprovision...
[SUCCESS] Successfully cleaned up example-cluster-01-abc123
  Freed: 5 EIPs, 0 NAT Gateways

===================================
     CLEANUP SUMMARY - us-east-1
===================================
Current EIP Usage: 295 / 300
Unassociated EIPs: 1
Clusters Processed: 5
===================================
```

#### Safety Features

1. **Dry-Run Mode**: Preview changes without making modifications
2. **Interactive Prompts**: Confirm each cleanup action
3. **Hive Verification**: Checks if cluster exists in Hive before cleanup
4. **Detailed Logging**: All actions logged with timestamps
5. **Prerequisite Checks**: Validates required tools before execution

#### Common Use Cases

**Weekly Leak Detection**:
```bash
# Add to crontab
0 2 * * 1 /path/to/cleanup-leaked-aws-resources.sh \
  --region us-east-1 \
  --dry-run \
  --secret aws-creds \
  --kubeconfig /path/to/kubeconfig | \
  mail -s "Weekly Leak Report - us-east-1" team@example.com
```

**Multi-Region Scan**:
```bash
for region in us-east-1 us-east-2 us-west-2; do
  echo "=== Scanning $region ==="
  ./cleanup-leaked-aws-resources.sh \
    --region $region \
    --dry-run \
    --secret aws-creds
done
```

**Emergency Cleanup**:
```bash
# When at EIP limit and need immediate capacity
./cleanup-leaked-aws-resources.sh \
  --region us-east-1 \
  --auto-cleanup \
  --secret aws-creds
```

#### Troubleshooting

**Issue**: `hiveutil not found`
```bash
# Install from Hive repository
cd /path/to/hive
make hiveutil
sudo cp bin/hiveutil /usr/local/bin/
```

**Issue**: `AWS credentials invalid`
```bash
# Verify credentials work
aws sts get-caller-identity --region us-east-1

# Check for newlines in secret
kubectl get secret your-secret -n namespace \
  -o jsonpath='{.data.aws_access_key_id}' | base64 -d | od -c
```

**Issue**: `Cluster found in Hive - NOT an orphan`
```
# This is expected - script only cleans orphaned clusters
# If cluster is in Hive, use normal Hive deprovision:
kubectl delete clusterdeployment.hive cluster-name -n namespace
```

#### Exit Codes

- `0`: Success (no leaks found or all cleanups successful)
- `1`: Error (missing prerequisites, failed cleanup, or invalid arguments)

#### Log Files

Cleanup logs are saved to `/tmp/cleanup-<cluster-name>.log` for each cluster processed.

## Related Documentation

- [AWS Resource Leak Detection and Cleanup Guide](../docs/aws-resource-leak-detection-and-cleanup.md)
- [Cleanup Summary - November 2024](../docs/cleanup-summary-november-2024.md)
- [Hive Documentation](https://github.com/openshift/hive)

## Contributing

When modifying scripts:
1. Test in `--dry-run` mode first
2. Update this README with new features
3. Add examples for new use cases
4. Update the help message in the script

## Support

For issues or questions:
1. Check the troubleshooting section above
2. Review the comprehensive guide in `docs/`
3. Check Hive controller logs: `kubectl logs -n hive <hive-controller-pod>`
4. Verify AWS CloudTrail for API errors

---

**Last Updated**: November 6, 2024

