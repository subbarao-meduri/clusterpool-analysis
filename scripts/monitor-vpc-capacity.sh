#!/usr/bin/env bash

# Monitor VPC IP capacity for BYO VPC SNO clusters
# Usage: ./monitor-vpc-capacity.sh [--subnet subnet-id] [--region region]

set -e -o pipefail

# Default values
REGION="${AWS_REGION:-us-east-1}"
PRIVATE_SUBNET="${VPC_PRIVATE_SUBNET:-subnet-xxxxxxxxxxxxxxxxx}"
ALERT_THRESHOLD=80  # Alert when capacity exceeds this percentage

# Parse arguments
while [[ $# -gt 0 ]]; do
  case $1 in
    --subnet)
      PRIVATE_SUBNET="$2"
      shift 2
      ;;
    --region)
      REGION="$2"
      shift 2
      ;;
    --threshold)
      ALERT_THRESHOLD="$2"
      shift 2
      ;;
    --help)
      cat <<EOF
Monitor VPC IP capacity for BYO VPC SNO clusters

Usage: $0 [OPTIONS]

Options:
  --subnet SUBNET_ID       Private subnet ID to monitor (default: from config or environment)
  --region REGION          AWS region (default: us-east-1)
  --threshold PERCENT      Alert threshold percentage (default: 80)
  --help                   Show this help message

Environment Variables:
  AWS_REGION              AWS region to use
  VPC_PRIVATE_SUBNET      Private subnet to monitor

Examples:
  $0
  $0 --subnet subnet-abc123 --region us-west-2
  $0 --threshold 90

Exit Codes:
  0 - Normal capacity
  1 - Above threshold or errors
  2 - Critical issues found
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      exit 1
      ;;
  esac
done

echo "======================================================"
echo "VPC IP Capacity Monitor"
echo "======================================================"
echo "Date: $(date)"
echo "Region: $REGION"
echo "Subnet: $PRIVATE_SUBNET"
echo ""

# Get subnet information
SUBNET_INFO=$(aws ec2 describe-subnets --region "$REGION" \
  --subnet-ids "$PRIVATE_SUBNET" \
  --query 'Subnets[0]' 2>/dev/null || echo "ERROR")

if [ "$SUBNET_INFO" = "ERROR" ]; then
  echo "❌ ERROR: Failed to get subnet information"
  echo "Check that subnet $PRIVATE_SUBNET exists in region $REGION"
  exit 2
fi

# Extract subnet details
CIDR=$(echo "$SUBNET_INFO" | jq -r '.CidrBlock')
AVAILABLE=$(echo "$SUBNET_INFO" | jq -r '.AvailableIpAddressCount')
VPC_ID=$(echo "$SUBNET_INFO" | jq -r '.VpcId')

# Calculate total usable IPs (total - 5 AWS reserved)
CIDR_PREFIX=$(echo "$CIDR" | cut -d'/' -f2)
TOTAL_IPS=$((2 ** (32 - CIDR_PREFIX)))
USABLE_IPS=$((TOTAL_IPS - 5))
USED_IPS=$((USABLE_IPS - AVAILABLE))
CAPACITY_PCT=$(echo "scale=2; $USED_IPS * 100 / $USABLE_IPS" | bc)

# Calculate cluster capacity (assuming 20 IPs per cluster)
IPS_PER_CLUSTER=20
CURRENT_CLUSTERS=$((USED_IPS / IPS_PER_CLUSTER))
REMAINING_CAPACITY=$((AVAILABLE / IPS_PER_CLUSTER))
TOTAL_CAPACITY=$((USABLE_IPS / IPS_PER_CLUSTER))

echo "======================================================"
echo "Subnet Information"
echo "======================================================"
echo "VPC ID:           $VPC_ID"
echo "Subnet CIDR:      $CIDR"
echo "Total IPs:        $TOTAL_IPS"
echo "AWS Reserved:     5"
echo "Usable IPs:       $USABLE_IPS"
echo ""

echo "======================================================"
echo "Current Usage"
echo "======================================================"
echo "Used IPs:         $USED_IPS"
echo "Available IPs:    $AVAILABLE"
echo "Capacity:         ${CAPACITY_PCT}%"
echo ""

echo "======================================================"
echo "Cluster Capacity (@ 20 IPs/cluster)"
echo "======================================================"
echo "Current Clusters: ~$CURRENT_CLUSTERS"
echo "Max Capacity:     ~$TOTAL_CAPACITY clusters"
echo "Remaining:        ~$REMAINING_CAPACITY clusters"
echo ""

# Check for orphaned ENIs
ORPHANED_ENIS=$(aws ec2 describe-network-interfaces --region "$REGION" \
  --filters "Name=subnet-id,Values=$PRIVATE_SUBNET" "Name=status,Values=available" \
  --query 'NetworkInterfaces[?TagSet[?starts_with(Key, `kubernetes.io/cluster/`)]]' \
  --output json 2>/dev/null || echo "[]")

ORPHANED_COUNT=$(echo "$ORPHANED_ENIS" | jq 'length')

if [ "$ORPHANED_COUNT" -gt 0 ]; then
  echo "======================================================"
  echo "⚠️  Orphaned Network Interfaces"
  echo "======================================================"
  echo "Found: $ORPHANED_COUNT orphaned ENIs"
  echo ""
  
  echo "$ORPHANED_ENIS" | jq -r '.[] | 
    "ENI ID: " + .NetworkInterfaceId + 
    "\nPrivate IP: " + .PrivateIpAddress + 
    "\nDescription: " + .Description + 
    "\n"'
  
  echo "These may be from failed cluster deprovisions."
  echo "Run cleanup-leaked-vpc-resources.sh to investigate."
  echo ""
fi

# Status assessment
EXIT_CODE=0
STATUS="✅ HEALTHY"

if [ "$ORPHANED_COUNT" -gt 5 ]; then
  STATUS="⚠️  WARNING: Orphaned resources detected"
  EXIT_CODE=1
fi

if (( $(echo "$CAPACITY_PCT >= $ALERT_THRESHOLD" | bc -l) )); then
  STATUS="⚠️  WARNING: Capacity above ${ALERT_THRESHOLD}%"
  EXIT_CODE=1
fi

if [ "$AVAILABLE" -lt 100 ]; then
  STATUS="🔴 CRITICAL: Less than 100 IPs available"
  EXIT_CODE=2
fi

echo "======================================================"
echo "Status: $STATUS"
echo "======================================================"

if [ $EXIT_CODE -ne 0 ]; then
  echo ""
  echo "Recommended Actions:"
  
  if (( $(echo "$CAPACITY_PCT >= $ALERT_THRESHOLD" | bc -l) )); then
    echo "  - Consider creating additional VPC"
    echo "  - Review and delete unused clusters"
    echo "  - Check for failed deprovisions"
  fi
  
  if [ "$ORPHANED_COUNT" -gt 0 ]; then
    echo "  - Run: ./check-orphaned-resources.sh --subnet $PRIVATE_SUBNET"
    echo "  - Clean up leaked resources if confirmed orphaned"
  fi
  
  if [ "$AVAILABLE" -lt 100 ]; then
    echo "  - URGENT: Create new VPC immediately"
    echo "  - Stop provisioning new clusters in this VPC"
  fi
fi

echo ""
echo "Report generated: $(date)"

exit $EXIT_CODE

