# Ghost Cluster Cleanup Guide

## Overview

This guide explains how to safely clean up "ghost" ClusterDeployment records in Hive that have no backing AWS infrastructure.

**Generated:** November 14, 2025
**Status:** 148 total clusters found, ~14+ ghost clusters identified from 2021-2022

## What are Ghost Clusters?

Ghost clusters are ClusterDeployment objects in Kubernetes that:
- Have no running EC2 instances in AWS
- Have no VPCs or other AWS resources
- Were never properly deprovisioned
- Are wasting etcd space and cluttering inventory

## Current Ghost Clusters Identified

### Ancient Clusters (>4 years old)

| Cluster Name | Age (Days) | Created | Status |
|--------------|------------|---------|--------|
| rbobbitt-pool-kphnf | 1,595 | Jul 2, 2021 | No instances, no VPC |
| rbobbitt-pool2-lkrs5 | 1,592 | Jul 5, 2021 | No instances, no VPC |
| aws-4-7-6-plwl6 | 1,575 | Jul 22, 2021 | No instances, no VPC |
| aws-4-7-6-9cksv | 1,575 | Jul 22, 2021 | No instances, no VPC |
| aws-4-7-6-gvn8n | 1,574 | Jul 23, 2021 | No instances, no VPC |
| aws-4-7-6-c7d2c | 1,570 | Jul 27, 2021 | No instances, no VPC |
| aws-4-7-6-5222g | 1,562 | Aug 4, 2021 | No instances, no VPC |
| aws-4-8-j5vdb | 1,561 | Aug 5, 2021 | No instances, no VPC |
| aws-4-7-x2zqk | 1,556 | Aug 10, 2021 | No instances, no VPC |
| aws-4-8-snow-tzwtr | 1,556 | Aug 10, 2021 | No instances, no VPC |

**Total identified:** ~14+ clusters from 2021 era

## Cost Impact

**Good News:**
- ✅ No ongoing AWS costs (resources already cleaned up)
- ✅ No NAT Gateways consuming $32.40/month
- ✅ No Elastic IPs consuming quota

**Technical Debt:**
- ⚠️ Wasting etcd storage space
- ⚠️ Cluttering Hive inventory
- ⚠️ Confusing audit reports
- ⚠️ Preventing namespace reuse

## Cleanup Script Usage

### Location
```bash
/path/to/clusterpool-analysis/scripts/cleanup-ghost-clusters.sh
```

### Basic Usage

#### 1. Dry Run (Safe - Preview Only)
```bash
cd /path/to/clusterpool-analysis/scripts
./cleanup-ghost-clusters.sh --dry-run
```

This will:
- ✅ Show what would be deleted
- ✅ Verify no AWS resources exist
- ✅ Check for running instances
- ❌ NOT make any changes

#### 2. Clean Clusters Older Than 3 Years
```bash
./cleanup-ghost-clusters.sh --dry-run --age-days 1095
```

#### 3. Execute Cleanup (Actually Delete)
```bash
./cleanup-ghost-clusters.sh --execute --age-days 1095
```

⚠️ **WARNING:** `--execute` mode will actually delete resources!

### Advanced Options

```bash
# Clean clusters older than 2 years
./cleanup-ghost-clusters.sh --execute --age-days 730

# Specify different region
./cleanup-ghost-clusters.sh --dry-run --region us-east-2

# Show help
./cleanup-ghost-clusters.sh --help
```

## Safety Features

The script includes multiple safety checks:

### 1. Age Verification
- Only processes clusters older than specified age
- Default: 1095 days (3 years)

### 2. Instance Check
```bash
# Verifies no EC2 instances exist
aws ec2 describe-instances --filters "Name=tag:Name,Values=<cluster>*"
```
- ✅ Proceeds if 0 instances
- ⛔ SKIPS if any instances found

### 3. VPC Check
```bash
# Verifies no VPCs with cluster tag
aws ec2 describe-vpcs --filters "Name=tag:kubernetes.io/cluster/<infra-id>,Values=owned"
```
- ✅ Proceeds if no VPCs
- ⚠️ Warns if VPC exists (but proceeds if no NAT Gateways)

### 4. NAT Gateway Check
```bash
# Verifies no active NAT Gateways
aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=<vpc>"
```
- ✅ Proceeds if 0 NAT Gateways
- ⛔ SKIPS if NAT Gateways exist (resource leak - needs AWS cleanup first)

## Manual Cleanup (Alternative)

If you prefer to clean up individual clusters manually:

```bash
# 1. Verify cluster has no resources
export KUBECONFIG=${HOME}/path/to/your/kubeconfig
oc get clusterdeployment.hive <cluster-name> -n <namespace> -o yaml

# 2. Check AWS
aws ec2 describe-instances --region us-east-1 \
  --filters "Name=tag:Name,Values=<cluster-name>*" \
  "Name=instance-state-name,Values=running,stopped,pending"

# 3. Remove finalizers
oc patch clusterdeployment.hive <cluster-name> -n <namespace> \
  --type json -p='[{"op": "remove", "path": "/metadata/finalizers"}]'

# 4. Delete ClusterDeployment
oc delete clusterdeployment.hive <cluster-name> -n <namespace>

# 5. Delete namespace
oc delete namespace <namespace>
```

## What Gets Deleted

When you execute cleanup:

1. **ClusterDeployment object** - The Hive resource definition
2. **Namespace** - The Kubernetes namespace for the cluster
3. **Related secrets** - AWS credentials and other cluster secrets

**What does NOT get deleted:**
- AWS resources (must already be cleaned up)
- ClusterPool definitions (shared resources)
- ClusterImageSets (OpenShift version definitions)

## Logs and Verification

### Log Files
Each run creates a timestamped log file:
```bash
/tmp/ghost-cluster-cleanup-YYYYMMDD-HHMMSS.log
```

### Verify Deletion
```bash
# Check cluster is gone
oc get clusterdeployment.hive <cluster-name> -n <namespace>
# Should return: Error from server (NotFound)

# Check namespace is gone
oc get namespace <namespace>
# Should return: Error from server (NotFound)
```

## Expected Results

### Dry Run Output
```
================================================================================
 GHOST CLUSTER CLEANUP SCRIPT
================================================================================
Mode: DRY RUN (no changes will be made)
Minimum age: 1095 days

Cluster: rbobbitt-pool-kphnf
  Age: 1595 days
  ✓ No running instances
  ✓ No VPCs found
  ✓ Cluster is a GHOST (safe to delete)
  [DRY RUN] Would remove finalizers and delete ClusterDeployment

================================================================================
 CLEANUP SUMMARY
================================================================================
Total clusters processed:    20
Ghost clusters deleted:      14
Clusters skipped (active):   6
```

### Execute Output
Same as above but will actually perform deletions and show:
```
  Removing finalizers...
  Deleting ClusterDeployment...
  Deleting namespace...
  ✓ Successfully deleted
```

## Troubleshooting

### Error: "Failed to load AWS credentials"
```bash
# Verify secret exists
oc --kubeconfig=${KUBECONFIG} get secret \
  ${AWS_CREDENTIALS_SECRET} -n ${AWS_CREDENTIALS_NAMESPACE}

# Verify you have access
oc whoami
```

### Error: "VPC exists with active NAT Gateways"
This means the cluster has AWS resources that need cleanup first:

```bash
# Use hiveutil to clean AWS resources
${HOME}/go/bin/hiveutil --region=us-east-1 aws-tag-deprovision \
  kubernetes.io/cluster/<infra-id>=owned

# Then re-run the ghost cleanup script
```

### Error: "Failed to remove finalizers"
```bash
# Manually remove finalizers
oc edit clusterdeployment.hive <cluster-name> -n <namespace>
# Delete the entire "finalizers:" section

# Or use patch
oc patch clusterdeployment.hive <cluster-name> -n <namespace> \
  --type json -p='[{"op": "replace", "path": "/metadata/finalizers", "value": []}]'
```

## Recommended Workflow

### Phase 1: Dry Run (Week 1)
1. Run dry run to identify all ghost clusters
2. Review the list with stakeholders
3. Verify ages and confirm no active clusters

```bash
./cleanup-ghost-clusters.sh --dry-run --age-days 1095 > /tmp/ghost-list.txt
# Review /tmp/ghost-list.txt
```

### Phase 2: Conservative Cleanup (Week 2)
1. Start with very old clusters (>3 years)
2. Execute cleanup in small batches

```bash
# Clean 4+ year old clusters first
./cleanup-ghost-clusters.sh --execute --age-days 1460
```

### Phase 3: Aggressive Cleanup (Week 3)
1. Clean 2+ year old clusters
2. Monitor for any issues

```bash
./cleanup-ghost-clusters.sh --execute --age-days 730
```

### Phase 4: Ongoing Maintenance
1. Run monthly to catch new ghost clusters
2. Set age threshold to 90 days for abandoned dev clusters

```bash
# Monthly cron job
0 0 1 * * /path/to/cleanup-ghost-clusters.sh --execute --age-days 90
```

## Post-Cleanup Validation

After cleanup, verify:

```bash
# 1. Check total cluster count decreased
oc get clusterdeployment.hive -A --no-headers | wc -l

# 2. Check for any remaining old clusters
oc get clusterdeployment.hive -A \
  --sort-by=.metadata.creationTimestamp | head -20

# 3. Check namespace count
oc get namespaces | grep -c "cluster-"

# 4. No orphaned namespaces without ClusterDeployments
for ns in $(oc get ns -o name | grep cluster-); do
  cluster_name=$(echo $ns | sed 's|namespace/||')
  if ! oc get clusterdeployment.hive -A | grep -q "$cluster_name"; then
    echo "Orphaned namespace: $cluster_name"
  fi
done
```

## Success Metrics

Track these improvements after cleanup:

- **etcd size reduction:** Check Kubernetes etcd metrics
- **Faster Hive controller reconciliation:** Fewer objects to process
- **Cleaner audit reports:** Only active clusters shown
- **Namespace availability:** Old namespaces available for reuse

## Prevention Strategies

To avoid future ghost clusters:

### 1. Lifecycle Policies
```yaml
# Add to ClusterPool definition
spec:
  maxConcurrent: 10
  maxSize: 15
  runningCount: 5
  # Add TTL for unclaimed clusters
  claims:
    lifetime: "72h"  # Auto-cleanup after 3 days
```

### 2. Monitoring Alerts
```bash
# Alert on old clusters
oc get clusterdeployment.hive -A -o json | \
  jq -r '.items[] | select(
    (.metadata.creationTimestamp | fromdateiso8601) < (now - (90 * 86400))
  ) | .metadata.name'
```

### 3. Owner Tags
Require all clusters to have owner metadata:
```yaml
metadata:
  annotations:
    owner: "team-name"
    purpose: "dev/test/prod"
    expiration: "2025-12-31"
```

### 4. Regular Audits
Schedule weekly reviews:
```bash
# Weekly audit script
./cleanup-ghost-clusters.sh --dry-run --age-days 30 | \
  mail -s "Weekly Ghost Cluster Report" team@example.com
```

## Related Scripts

- `check-orphaned-resources.sh` - Scans for leaked AWS resources
- `cleanup-leaked-clusters-nov-14.sh` - Specific cleanup from Nov 14
- `sync-credentials-and-cleanup.sh` - Fix credential issues before cleanup
- `daily-vpc-health-check.sh` - Monitor VPC/EIP usage

## Support and Questions

For issues or questions:
1. Check logs in `/tmp/ghost-cluster-cleanup-*.log`
2. Review this guide's troubleshooting section
3. Verify AWS credentials are current
4. Check Hive controller status: `oc get pods -n hive`

## Changelog

**2025-11-14:**
- Initial version
- Identified 14+ ghost clusters from 2021-2022
- All verified to have no AWS resources
- Safe to clean up

---

**Last Updated:** November 14, 2025
**Script Version:** 1.0
**Author:** Claude AI - AWS Systems Administration Expert
