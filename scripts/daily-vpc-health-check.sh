#!/usr/bin/env bash

# Daily VPC health check for BYO VPC SNO clusters
# Usage: ./daily-vpc-health-check.sh [--email recipient@example.com]

set -e -o pipefail

# Default values
REGION="${AWS_REGION:-us-east-1}"
PRIVATE_SUBNET="${VPC_PRIVATE_SUBNET:-subnet-xxxxxxxxxxxxxxxxx}"
EMAIL=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Parse arguments
while [[ $# -gt 0 ]]; do
  case $1 in
    --email)
      EMAIL="$2"
      shift 2
      ;;
    --region)
      REGION="$2"
      shift 2
      ;;
    --subnet)
      PRIVATE_SUBNET="$2"
      shift 2
      ;;
    --help)
      cat <<EOF
Daily VPC health check for BYO VPC SNO clusters

Usage: $0 [OPTIONS]

Options:
  --email EMAIL            Send report to this email address
  --region REGION          AWS region (default: us-east-1)
  --subnet SUBNET_ID       Private subnet ID (default: from config or environment)
  --help                   Show this help message

Description:
  Runs comprehensive health checks on VPC resources:
    - IP capacity monitoring
    - Orphaned resource detection
    - ClusterPool status
    - Recent deprovision failures

  Can be scheduled via cron for daily reports:
    0 9 * * * /path/to/daily-vpc-health-check.sh --email team@example.com

Exit Codes:
  0 - All checks passed
  1 - Warnings detected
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

REPORT_FILE="/tmp/vpc-health-check-$(date +%Y%m%d-%H%M%S).txt"

# Redirect output to file and stdout
exec &> >(tee "$REPORT_FILE")

echo "============================================================"
echo "VPC Health Check Report"
echo "============================================================"
echo "Date: $(date)"
echo "Region: $REGION"
echo "Subnet: $PRIVATE_SUBNET"
echo ""

EXIT_CODE=0
WARNINGS=0
CRITICAL=0

# Check 1: VPC Capacity
echo "============================================================"
echo "[1/4] Checking VPC IP Capacity"
echo "============================================================"
echo ""

if [ -f "$SCRIPT_DIR/monitor-vpc-capacity.sh" ]; then
  if ! "$SCRIPT_DIR/monitor-vpc-capacity.sh" --subnet "$PRIVATE_SUBNET" --region "$REGION"; then
    CAPACITY_EXIT=$?
    if [ $CAPACITY_EXIT -eq 2 ]; then
      CRITICAL=$((CRITICAL + 1))
      EXIT_CODE=2
    elif [ $CAPACITY_EXIT -eq 1 ]; then
      WARNINGS=$((WARNINGS + 1))
      [ $EXIT_CODE -lt 1 ] && EXIT_CODE=1
    fi
  fi
else
  echo "⚠️  Warning: monitor-vpc-capacity.sh not found"
  WARNINGS=$((WARNINGS + 1))
  [ $EXIT_CODE -lt 1 ] && EXIT_CODE=1
fi

echo ""

# Check 2: Orphaned Resources
echo "============================================================"
echo "[2/4] Checking for Orphaned Resources"
echo "============================================================"
echo ""

if [ -f "$SCRIPT_DIR/check-orphaned-resources.sh" ]; then
  if ! "$SCRIPT_DIR/check-orphaned-resources.sh" --subnet "$PRIVATE_SUBNET" --region "$REGION"; then
    WARNINGS=$((WARNINGS + 1))
    [ $EXIT_CODE -lt 1 ] && EXIT_CODE=1
  fi
else
  echo "⚠️  Warning: check-orphaned-resources.sh not found"
  WARNINGS=$((WARNINGS + 1))
  [ $EXIT_CODE -lt 1 ] && EXIT_CODE=1
fi

echo ""

# Check 3: ClusterPool Status
echo "============================================================"
echo "[3/4] Checking ClusterPool Status"
echo "============================================================"
echo ""

if command -v kubectl &> /dev/null && [ -n "$KUBECONFIG" ]; then
  echo "Fetching ClusterPool status..."
  
  POOLS=$(kubectl get clusterpool -n acm-observability-usa \
    -l byo-vpc=true \
    -o json 2>/dev/null || echo '{"items":[]}')
  
  POOL_COUNT=$(echo "$POOLS" | jq '.items | length')
  
  if [ "$POOL_COUNT" -eq 0 ]; then
    echo "ℹ️  No BYO VPC ClusterPools found"
  else
    echo "Found $POOL_COUNT BYO VPC ClusterPool(s):"
    echo ""
    
    echo "$POOLS" | jq -r '.items[] | 
      "Pool: " + .metadata.name +
      "\n  Size: " + (.spec.size | tostring) +
      "\n  Running: " + (.spec.runningCount | tostring) +
      "\n  Ready: " + ((.status.ready // 0) | tostring) +
      "\n  Standby: " + ((.status.standby // 0) | tostring) +
      "\n"'
    
    # Check for pools with issues
    PROBLEM_POOLS=$(echo "$POOLS" | jq -r '.items[] | 
      select(.status.ready < .spec.runningCount) | 
      .metadata.name')
    
    if [ -n "$PROBLEM_POOLS" ]; then
      echo "⚠️  Pools with insufficient ready clusters:"
      echo "$PROBLEM_POOLS" | while read pool; do
        echo "  - $pool"
      done
      WARNINGS=$((WARNINGS + 1))
      [ $EXIT_CODE -lt 1 ] && EXIT_CODE=1
    fi
  fi
else
  echo "ℹ️  Skipping ClusterPool check (kubectl not available or KUBECONFIG not set)"
fi

echo ""

# Check 4: Recent Deprovision Failures
echo "============================================================"
echo "[4/4] Checking for Recent Deprovision Failures"
echo "============================================================"
echo ""

if command -v kubectl &> /dev/null && [ -n "$KUBECONFIG" ]; then
  echo "Checking ClusterDeployments..."
  
  FAILED_DEPROVISIONS=$(kubectl get clusterdeployment -A \
    -o json 2>/dev/null | jq -r '.items[] | 
    select(.status.conditions[]? | 
      select(.type == "DeprovisionFailed" and .status == "True")) |
    .metadata.namespace + "/" + .metadata.name')
  
  if [ -n "$FAILED_DEPROVISIONS" ]; then
    echo "⚠️  Found failed deprovisions:"
    echo "$FAILED_DEPROVISIONS" | while read cd; do
      echo "  - $cd"
    done
    WARNINGS=$((WARNINGS + 1))
    [ $EXIT_CODE -lt 1 ] && EXIT_CODE=1
  else
    echo "✅ No failed deprovisions detected"
  fi
else
  echo "ℹ️  Skipping deprovision check (kubectl not available)"
fi

echo ""

# Final Summary
echo "============================================================"
echo "Health Check Summary"
echo "============================================================"
echo ""

if [ $CRITICAL -gt 0 ]; then
  echo "🔴 STATUS: CRITICAL"
  echo "Critical Issues: $CRITICAL"
elif [ $WARNINGS -gt 0 ]; then
  echo "⚠️  STATUS: WARNING"
  echo "Warnings: $WARNINGS"
else
  echo "✅ STATUS: HEALTHY"
  echo "All checks passed"
fi

echo ""
echo "Report saved to: $REPORT_FILE"
echo ""

# Send email if requested
if [ -n "$EMAIL" ]; then
  SUBJECT="VPC Health Check - "
  if [ $CRITICAL -gt 0 ]; then
    SUBJECT="${SUBJECT}CRITICAL"
  elif [ $WARNINGS -gt 0 ]; then
    SUBJECT="${SUBJECT}WARNING"
  else
    SUBJECT="${SUBJECT}OK"
  fi
  
  if command -v mail &> /dev/null; then
    mail -s "$SUBJECT" "$EMAIL" < "$REPORT_FILE"
    echo "📧 Report sent to $EMAIL"
  else
    echo "⚠️  'mail' command not found, cannot send email"
    echo "Install mailutils or configure sendmail to enable email reports"
  fi
fi

echo ""
echo "Recommendations:"

if [ $CRITICAL -gt 0 ]; then
  echo "  - Review critical issues immediately"
  echo "  - Consider stopping new cluster provisioning"
  echo "  - Create additional VPC capacity"
fi

if [ $WARNINGS -gt 0 ]; then
  echo "  - Review warnings in detail"
  echo "  - Plan capacity expansion if needed"
  echo "  - Clean up orphaned resources"
fi

echo ""
echo "For detailed information, see: $REPORT_FILE"

exit $EXIT_CODE

