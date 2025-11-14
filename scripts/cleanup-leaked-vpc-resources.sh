#!/usr/bin/env bash

# Clean up leaked cluster resources from BYO VPC
# Usage: ./cleanup-leaked-vpc-resources.sh --infra-id <infra-id> [OPTIONS]

set -e -o pipefail

# Default values
REGION="${AWS_REGION:-us-east-1}"
DRY_RUN=false
FORCE=false
INFRA_ID=""

# Parse arguments
while [[ $# -gt 0 ]]; do
  case $1 in
    --infra-id)
      INFRA_ID="$2"
      shift 2
      ;;
    --region)
      REGION="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --force)
      FORCE=true
      shift
      ;;
    --help)
      cat <<EOF
Clean up leaked cluster resources from BYO VPC

Usage: $0 --infra-id INFRA_ID [OPTIONS]

Required:
  --infra-id INFRA_ID      Cluster infrastructure ID to clean up

Options:
  --region REGION          AWS region (default: us-east-1)
  --dry-run                Show what would be deleted without actually deleting
  --force                  Skip confirmation prompts
  --help                   Show this help message

Description:
  Removes AWS resources for a cluster that failed to deprovision properly.
  This script will delete:
    - EC2 Instances
    - Network Interfaces
    - Elastic IPs
    - Load Balancers
    - Security Groups

WARNING: This script permanently deletes AWS resources!
         Only use for orphaned clusters where ClusterDeployment is already deleted.

Examples:
  # Dry run (safe)
  $0 --infra-id sno-4xlarge-420-abc123-xyz45 --dry-run

  # Interactive cleanup
  $0 --infra-id sno-4xlarge-420-abc123-xyz45

  # Automatic cleanup (use with caution!)
  $0 --infra-id sno-4xlarge-420-abc123-xyz45 --force

Exit Codes:
  0 - Success
  1 - User cancelled or errors
  2 - Invalid parameters
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      echo "Use --help for usage information"
      exit 2
      ;;
  esac
done

# Validate required parameters
if [ -z "$INFRA_ID" ]; then
  echo "❌ ERROR: --infra-id is required"
  echo "Use --help for usage information"
  exit 2
fi

echo "======================================================"
echo "Cluster Resource Cleanup"
echo "======================================================"
echo "Date: $(date)"
echo "Region: $REGION"
echo "Infrastructure ID: $INFRA_ID"
if [ "$DRY_RUN" = true ]; then
  echo "Mode: DRY RUN (no changes will be made)"
else
  echo "Mode: CLEANUP (resources will be deleted)"
fi
echo ""

# Safety check: Verify cluster doesn't exist in Hive
if command -v kubectl &> /dev/null; then
  echo "Checking if ClusterDeployment still exists..."
  if kubectl get clusterdeployment -A -o json 2>/dev/null | \
     jq -e ".items[] | select(.status.infraID == \"$INFRA_ID\")" > /dev/null 2>&1; then
    echo "❌ ERROR: ClusterDeployment still exists for $INFRA_ID"
    echo "This cluster is still active in Hive!"
    echo "Use 'kubectl delete clusterdeployment' instead of this script."
    exit 2
  fi
  echo "✅ Confirmed: No active ClusterDeployment found"
  echo ""
fi

# Scan for resources
echo "======================================================"
echo "Scanning for Resources"
echo "======================================================"
echo ""

# 1. Find instances
echo "[1/6] Scanning for EC2 instances..."
INSTANCES=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:kubernetes.io/cluster/$INFRA_ID,Values=owned" \
            "Name=instance-state-name,Values=running,stopped,stopping,pending" \
  --query 'Reservations[*].Instances[*].[InstanceId,State.Name,PrivateIpAddress]' \
  --output json 2>/dev/null || echo "[]")

INSTANCE_COUNT=$(echo "$INSTANCES" | jq 'length')
echo "   Found: $INSTANCE_COUNT instance(s)"

if [ "$INSTANCE_COUNT" -gt 0 ]; then
  echo "$INSTANCES" | jq -r '.[] | "   - " + .[0] + " (" + .[1] + ") " + .[2]'
fi
echo ""

# 2. Find network interfaces
echo "[2/6] Scanning for network interfaces..."
ENIS=$(aws ec2 describe-network-interfaces --region "$REGION" \
  --filters "Name=tag:kubernetes.io/cluster/$INFRA_ID,Values=owned" \
  --query 'NetworkInterfaces[*].[NetworkInterfaceId,Status,PrivateIpAddress]' \
  --output json 2>/dev/null || echo "[]")

ENI_COUNT=$(echo "$ENIS" | jq 'length')
echo "   Found: $ENI_COUNT network interface(s)"

if [ "$ENI_COUNT" -gt 0 ]; then
  echo "$ENIS" | jq -r '.[] | "   - " + .[0] + " (" + .[1] + ") " + .[2]'
fi
echo ""

# 3. Find Elastic IPs
echo "[3/6] Scanning for Elastic IPs..."
EIPS=$(aws ec2 describe-addresses --region "$REGION" \
  --filters "Name=tag:kubernetes.io/cluster/$INFRA_ID,Values=owned" \
  --query 'Addresses[*].[AllocationId,PublicIp,NetworkInterfaceId]' \
  --output json 2>/dev/null || echo "[]")

EIP_COUNT=$(echo "$EIPS" | jq 'length')
echo "   Found: $EIP_COUNT Elastic IP(s)"

if [ "$EIP_COUNT" -gt 0 ]; then
  echo "$EIPS" | jq -r '.[] | "   - " + .[0] + " (" + .[1] + ")"'
fi
echo ""

# 4. Find Load Balancers
echo "[4/6] Scanning for load balancers..."
LBS=$(aws elbv2 describe-load-balancers --region "$REGION" 2>/dev/null | \
  jq -r --arg infra "$INFRA_ID" '.LoadBalancers[] | 
    select(.LoadBalancerName | contains($infra)) | 
    [.LoadBalancerArn, .LoadBalancerName, .Type] | @json' || echo "")

LB_COUNT=$(echo "$LBS" | grep -c "LoadBalancerArn" || echo "0")
echo "   Found: $LB_COUNT load balancer(s)"

if [ "$LB_COUNT" -gt 0 ]; then
  echo "$LBS" | jq -r '"   - " + .[1] + " (" + .[2] + ")"'
fi
echo ""

# 5. Find Security Groups
echo "[5/6] Scanning for security groups..."
SGS=$(aws ec2 describe-security-groups --region "$REGION" \
  --filters "Name=tag:kubernetes.io/cluster/$INFRA_ID,Values=owned" \
  --query 'SecurityGroups[*].[GroupId,GroupName]' \
  --output json 2>/dev/null || echo "[]")

SG_COUNT=$(echo "$SGS" | jq 'length')
echo "   Found: $SG_COUNT security group(s)"

if [ "$SG_COUNT" -gt 0 ]; then
  echo "$SGS" | jq -r '.[] | "   - " + .[0] + " (" + .[1] + ")"'
fi
echo ""

# 6. Find Volumes
echo "[6/6] Scanning for EBS volumes..."
VOLUMES=$(aws ec2 describe-volumes --region "$REGION" \
  --filters "Name=tag:kubernetes.io/cluster/$INFRA_ID,Values=owned" \
  --query 'Volumes[*].[VolumeId,State,Size]' \
  --output json 2>/dev/null || echo "[]")

VOLUME_COUNT=$(echo "$VOLUMES" | jq 'length')
echo "   Found: $VOLUME_COUNT volume(s)"

if [ "$VOLUME_COUNT" -gt 0 ]; then
  echo "$VOLUMES" | jq -r '.[] | "   - " + .[0] + " (" + .[1] + ") " + (.[2] | tostring) + " GB"'
fi
echo ""

# Calculate total resources
TOTAL_RESOURCES=$((INSTANCE_COUNT + ENI_COUNT + EIP_COUNT + LB_COUNT + SG_COUNT + VOLUME_COUNT))

if [ "$TOTAL_RESOURCES" -eq 0 ]; then
  echo "======================================================"
  echo "✅ No resources found for $INFRA_ID"
  echo "======================================================"
  echo "The cluster has been properly cleaned up."
  exit 0
fi

echo "======================================================"
echo "Summary"
echo "======================================================"
echo "Total resources to clean up: $TOTAL_RESOURCES"
echo "  - EC2 Instances: $INSTANCE_COUNT"
echo "  - Network Interfaces: $ENI_COUNT"
echo "  - Elastic IPs: $EIP_COUNT"
echo "  - Load Balancers: $LB_COUNT"
echo "  - Security Groups: $SG_COUNT"
echo "  - EBS Volumes: $VOLUME_COUNT"
echo ""

if [ "$DRY_RUN" = true ]; then
  echo "======================================================"
  echo "DRY RUN MODE - No changes made"
  echo "======================================================"
  echo "To perform actual cleanup, run without --dry-run flag"
  exit 0
fi

# Confirmation prompt
if [ "$FORCE" != true ]; then
  echo "======================================================"
  echo "⚠️  WARNING: This will permanently delete these resources!"
  echo "======================================================"
  echo ""
  read -p "Are you sure you want to proceed? (yes/no): " CONFIRM
  
  if [ "$CONFIRM" != "yes" ]; then
    echo "Cleanup cancelled by user"
    exit 1
  fi
  echo ""
fi

# Cleanup function
cleanup_resource() {
  local resource_type=$1
  local resource_id=$2
  local command=$3
  
  echo "  Deleting $resource_type: $resource_id"
  if eval "$command" 2>&1 | tee /tmp/cleanup-error.log | grep -q "error"; then
    echo "    ⚠️  Warning: May have failed (check /tmp/cleanup-error.log)"
    return 1
  else
    echo "    ✅ Deleted"
    return 0
  fi
}

echo "======================================================"
echo "Starting Cleanup"
echo "======================================================"
echo ""

SUCCESS_COUNT=0
FAIL_COUNT=0

# 1. Terminate instances
if [ "$INSTANCE_COUNT" -gt 0 ]; then
  echo "[1/6] Terminating EC2 instances..."
  for instance_id in $(echo "$INSTANCES" | jq -r '.[] | .[0]'); do
    if cleanup_resource "instance" "$instance_id" \
       "aws ec2 terminate-instances --region $REGION --instance-ids $instance_id"; then
      SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
      FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
  done
  echo "  Waiting for instances to terminate..."
  sleep 30
  echo ""
fi

# 2. Delete load balancers
if [ "$LB_COUNT" -gt 0 ]; then
  echo "[2/6] Deleting load balancers..."
  for lb_arn in $(echo "$LBS" | jq -r '.[0]'); do
    if cleanup_resource "load balancer" "$lb_arn" \
       "aws elbv2 delete-load-balancer --region $REGION --load-balancer-arn $lb_arn"; then
      SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
      FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
  done
  echo "  Waiting for load balancers to delete..."
  sleep 30
  echo ""
fi

# 3. Release Elastic IPs
if [ "$EIP_COUNT" -gt 0 ]; then
  echo "[3/6] Releasing Elastic IPs..."
  for allocation_id in $(echo "$EIPS" | jq -r '.[] | .[0]'); do
    if cleanup_resource "Elastic IP" "$allocation_id" \
       "aws ec2 release-address --region $REGION --allocation-id $allocation_id"; then
      SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
      FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
  done
  echo ""
fi

# 4. Delete network interfaces
if [ "$ENI_COUNT" -gt 0 ]; then
  echo "[4/6] Deleting network interfaces..."
  for eni_id in $(echo "$ENIS" | jq -r '.[] | .[0]'); do
    if cleanup_resource "network interface" "$eni_id" \
       "aws ec2 delete-network-interface --region $REGION --network-interface-id $eni_id"; then
      SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
      FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
  done
  echo ""
fi

# 5. Delete volumes
if [ "$VOLUME_COUNT" -gt 0 ]; then
  echo "[5/6] Deleting EBS volumes..."
  for volume_id in $(echo "$VOLUMES" | jq -r '.[] | .[0]'); do
    if cleanup_resource "volume" "$volume_id" \
       "aws ec2 delete-volume --region $REGION --volume-id $volume_id"; then
      SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
      FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
  done
  echo ""
fi

# 6. Delete security groups (after resources are detached)
if [ "$SG_COUNT" -gt 0 ]; then
  echo "[6/6] Deleting security groups..."
  echo "  Waiting for resources to detach..."
  sleep 60
  
  for sg_id in $(echo "$SGS" | jq -r '.[] | .[0]'); do
    if cleanup_resource "security group" "$sg_id" \
       "aws ec2 delete-security-group --region $REGION --group-id $sg_id"; then
      SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
      FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
  done
  echo ""
fi

# Final summary
echo "======================================================"
echo "Cleanup Complete"
echo "======================================================"
echo "Successfully deleted: $SUCCESS_COUNT resource(s)"
echo "Failed: $FAIL_COUNT resource(s)"
echo ""

if [ $FAIL_COUNT -gt 0 ]; then
  echo "⚠️  Some resources failed to delete"
  echo "This is often due to:"
  echo "  - Resources still in use or not fully detached"
  echo "  - AWS API rate limiting"
  echo "  - Insufficient permissions"
  echo ""
  echo "You can:"
  echo "  1. Wait a few minutes and run this script again"
  echo "  2. Use hiveutil: hiveutil aws-tag-deprovision --region $REGION $INFRA_ID"
  echo "  3. Manually delete remaining resources in AWS Console"
  exit 1
else
  echo "✅ All resources successfully deleted"
  echo ""
  echo "Verify cleanup with:"
  echo "  ./check-orphaned-resources.sh --region $REGION"
  exit 0
fi

