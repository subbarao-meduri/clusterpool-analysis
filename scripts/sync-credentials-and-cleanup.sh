#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════
# SYNC AWS CREDENTIALS AND LET HIVE RETRY DEPROVISION
# ═══════════════════════════════════════════════════════════════════════
# Generated: 2025-11-14
# 
# This script fixes the root cause of DeprovisionFailed by syncing the
# current working AWS credentials to each cluster's namespace, then lets
# Hive automatically retry the deprovision.
# 
# This is the PROPER way to handle credential mismatches.
# ═══════════════════════════════════════════════════════════════════════

set -e

export KUBECONFIG=${KUBECONFIG:-${HOME}/.kube/config}

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

echo "╔════════════════════════════════════════════════════════════════════════╗"
echo "║   SYNC AWS CREDENTIALS AND LET HIVE RETRY DEPROVISION                 ║"
echo "╚════════════════════════════════════════════════════════════════════════╝"
echo ""
echo "This script will:"
echo "  1. Sync current AWS credentials to cluster namespaces"
echo "  2. Trigger Hive to retry deprovision"
echo "  3. Monitor cleanup progress"
echo ""
echo "Clusters to fix:"
echo "  • sno-4xlarge-419-btj8q (us-east-1)"
echo "  • sno-4xlarge-420-8qb4x (us-east-1)"
echo "  • sno-419-dxc9g (us-east-2)"
echo ""
read -p "Press Enter to continue or Ctrl+C to cancel..."
echo ""

# ═══════════════════════════════════════════════════════════════════════
# STEP 1: Get current working credentials
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 1: Extracting current working credentials"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

log_info "Reading from ${AWS_CREDENTIALS_SECRET}..."

CURRENT_ACCESS_KEY=$(oc get secret ${AWS_CREDENTIALS_SECRET} \
  -n ${AWS_CREDENTIALS_NAMESPACE} -o jsonpath='{.data.aws_access_key_id}')
CURRENT_SECRET_KEY=$(oc get secret ${AWS_CREDENTIALS_SECRET} \
  -n ${AWS_CREDENTIALS_NAMESPACE} -o jsonpath='{.data.aws_secret_access_key}')

if [ -z "$CURRENT_ACCESS_KEY" ] || [ -z "$CURRENT_SECRET_KEY" ]; then
  log_error "Failed to extract current credentials!"
  exit 1
fi

# Decode to verify (but keep base64 encoded for patching)
ACCESS_KEY_DECODED=$(echo "$CURRENT_ACCESS_KEY" | base64 -d)
echo "  Current ACCESS_KEY: $ACCESS_KEY_DECODED"
echo "  Credential length: $(echo -n "$ACCESS_KEY_DECODED" | wc -c) chars"

log_success "Current credentials extracted"
echo ""

# ═══════════════════════════════════════════════════════════════════════
# STEP 2: Show credential comparison
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 2: Current credential status"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

for cluster in sno-4xlarge-419-btj8q sno-4xlarge-420-8qb4x sno-419-dxc9g; do
  OLD_ACCESS_KEY=$(oc get secret ${cluster}-aws-creds -n $cluster \
    -o jsonpath='{.data.aws_access_key_id}' | base64 -d)
  
  echo "Cluster: $cluster"
  echo "  Old: $OLD_ACCESS_KEY"
  echo "  New: $ACCESS_KEY_DECODED"
  
  if [ "$OLD_ACCESS_KEY" = "$ACCESS_KEY_DECODED" ]; then
    echo "  Status: ✅ Already synced"
  else
    echo "  Status: ❌ Needs update"
  fi
  echo ""
done

# ═══════════════════════════════════════════════════════════════════════
# STEP 3: Sync credentials to cluster namespaces
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 3: Syncing credentials to cluster namespaces"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

for cluster in sno-4xlarge-419-btj8q sno-4xlarge-420-8qb4x sno-419-dxc9g; do
  log_info "Updating credentials for $cluster..."
  
  # Patch the secret with new credentials
  oc patch secret ${cluster}-aws-creds -n $cluster --type=json -p="[
    {\"op\": \"replace\", \"path\": \"/data/aws_access_key_id\", \"value\": \"$CURRENT_ACCESS_KEY\"},
    {\"op\": \"replace\", \"path\": \"/data/aws_secret_access_key\", \"value\": \"$CURRENT_SECRET_KEY\"}
  ]"
  
  log_success "Credentials synced for $cluster"
done

echo ""
log_success "All credentials synced!"
echo ""

# ═══════════════════════════════════════════════════════════════════════
# STEP 4: Trigger Hive to retry deprovision
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 4: Triggering Hive to retry deprovision"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

log_info "Hive will automatically retry deprovision within a few minutes."
log_info "We can speed this up by annotating the ClusterDeployments..."
echo ""

for cluster in sno-4xlarge-419-btj8q sno-4xlarge-420-8qb4x sno-419-dxc9g; do
  log_info "Annotating $cluster to trigger retry..."
  
  # Add an annotation to trigger Hive reconciliation
  oc annotate clusterdeployment.hive $cluster -n $cluster \
    credential-sync-timestamp="$(date +%s)" --overwrite
  
  log_success "Annotation added for $cluster"
done

echo ""
log_success "All clusters annotated. Hive should retry deprovision soon."
echo ""

# ═══════════════════════════════════════════════════════════════════════
# STEP 5: Delete ClusterClaims to trigger deletion
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 5: Deleting ClusterClaims (if not already deleted)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

for claim in example-hub-1 example-hub-2 example-spoke; do
  log_info "Deleting ClusterClaim: $claim"
  oc delete clusterclaim.hive "$claim" --timeout=10s 2>/dev/null && \
    log_success "ClusterClaim $claim deleted" || \
    log_info "  ClusterClaim $claim not found or already deleted"
done

echo ""

# ═══════════════════════════════════════════════════════════════════════
# STEP 6: Monitor deprovision progress
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 6: Monitoring deprovision progress"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

log_info "Monitoring clusters for 2 minutes..."
log_info "Press Ctrl+C to stop monitoring (cleanup will continue in background)"
echo ""

monitor_cluster() {
  local cluster=$1
  local status=$(oc get clusterdeployment.hive -n $cluster $cluster \
    -o jsonpath='{.status.conditions[?(@.type=="DeprovisionLaunchError")].message}' 2>/dev/null || echo "DELETED")
  
  if [ "$status" = "DELETED" ]; then
    echo "  $cluster: ✅ Successfully deleted"
  elif [ -z "$status" ]; then
    echo "  $cluster: 🔄 Deprovisioning in progress..."
  elif [ "$status" = "Credential check failed" ]; then
    echo "  $cluster: ⏳ Still showing credential error (may need more time)"
  else
    echo "  $cluster: Status: $status"
  fi
}

# Monitor for 2 minutes
for i in {1..24}; do
  echo "Check $i/24 ($(date '+%H:%M:%S')):"
  
  monitor_cluster "sno-4xlarge-419-btj8q"
  monitor_cluster "sno-4xlarge-420-8qb4x"
  monitor_cluster "sno-419-dxc9g"
  
  echo ""
  
  # Check if all are deleted
  if ! oc get clusterdeployment.hive -n sno-4xlarge-419-btj8q sno-4xlarge-419-btj8q &>/dev/null && \
     ! oc get clusterdeployment.hive -n sno-4xlarge-420-8qb4x sno-4xlarge-420-8qb4x &>/dev/null && \
     ! oc get clusterdeployment.hive -n sno-419-dxc9g sno-419-dxc9g &>/dev/null; then
    log_success "All clusters successfully deleted!"
    break
  fi
  
  if [ $i -lt 24 ]; then
    sleep 5
  fi
done

echo ""
echo "═══════════════════════════════════════════════════════════════════════"
echo "✅ CREDENTIAL SYNC COMPLETE"
echo "═══════════════════════════════════════════════════════════════════════"
echo ""
echo "Summary:"
echo "  • Synced current AWS credentials to all 3 cluster namespaces"
echo "  • Deleted ClusterClaims"
echo "  • Annotated ClusterDeployments to trigger Hive retry"
echo ""
echo "What happens next:"
echo "  • Hive will detect the updated credentials"
echo "  • Hive will automatically retry deprovision with correct credentials"
echo "  • AWS resources will be cleaned up properly"
echo "  • ClusterDeployments will be removed automatically"
echo ""
echo "To check status manually:"
echo "  oc get clusterdeployment.hive -n sno-4xlarge-419-btj8q"
echo "  oc get clusterdeployment.hive -n sno-4xlarge-420-8qb4x"
echo "  oc get clusterdeployment.hive -n sno-419-dxc9g"
echo ""
echo "To check detailed conditions:"
echo "  oc describe clusterdeployment.hive -n sno-4xlarge-420-8qb4x sno-4xlarge-420-8qb4x"
echo ""

