#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════
# SYNC AWS CREDENTIALS AND LET HIVE RETRY DEPROVISION
# ═══════════════════════════════════════════════════════════════════════
# Updated: 2025-11-19
# 
# This script fixes the root cause of DeprovisionFailed by syncing the
# current working AWS credentials to each cluster's namespace, then lets
# Hive automatically retry the deprovision.
# 
# This is the PROPER way to handle credential mismatches.
# 
# Usage:
#   ./sync-credentials-and-cleanup.sh [options]
#   
# Options:
#   --auto-discover     Automatically find all clusters with mismatched credentials
#   --clusters "ns1 ns2 ns3"  Fix specific cluster namespaces
#   --dry-run          Show what would be fixed without making changes
#   --no-interactive   Skip confirmation prompt
# ═══════════════════════════════════════════════════════════════════════

set -e

# Get script directory to find config.env
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/../config.env"

# Load configuration
if [ ! -f "$CONFIG_FILE" ]; then
    echo "ERROR: config.env not found at $CONFIG_FILE"
    echo "Please copy config.env.example to config.env and configure it."
    exit 1
fi

source "$CONFIG_FILE"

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

# ═══════════════════════════════════════════════════════════════════════
# PARSE COMMAND LINE ARGUMENTS
# ═══════════════════════════════════════════════════════════════════════

AUTO_DISCOVER=false
DRY_RUN=false
NO_INTERACTIVE=false
SPECIFIC_CLUSTERS=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --auto-discover)
            AUTO_DISCOVER=true
            shift
            ;;
        --clusters)
            SPECIFIC_CLUSTERS="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --no-interactive)
            NO_INTERACTIVE=true
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [options]"
            echo ""
            echo "Options:"
            echo "  --auto-discover          Auto-discover clusters with credential mismatches"
            echo "  --clusters \"ns1 ns2\"     Fix specific cluster namespaces"
            echo "  --dry-run                Show what would be fixed without making changes"
            echo "  --no-interactive         Skip confirmation prompt"
            echo "  -h, --help               Show this help message"
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            echo "Use --help for usage information"
            exit 1
            ;;
    esac
done

echo "╔════════════════════════════════════════════════════════════════════════╗"
echo "║   SYNC AWS CREDENTIALS AND LET HIVE RETRY DEPROVISION                 ║"
echo "╚════════════════════════════════════════════════════════════════════════╝"
echo ""
echo "Configuration:"
echo "  Namespace: ${CLUSTER_CLAIMS_NAMESPACE}"
echo "  Credentials: ${AWS_CREDENTIALS_SECRET}"
echo "  KUBECONFIG: ${KUBECONFIG}"
echo ""

if [ "$DRY_RUN" = true ]; then
    log_warning "DRY RUN MODE - No changes will be made"
    echo ""
fi

# ═══════════════════════════════════════════════════════════════════════
# STEP 1: Get current working credentials
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 1: Extracting current working credentials"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

log_info "Reading from ${AWS_CREDENTIALS_SECRET} in ${AWS_CREDENTIALS_NAMESPACE}..."

CURRENT_ACCESS_KEY=$(oc get secret ${AWS_CREDENTIALS_SECRET} \
  -n ${AWS_CREDENTIALS_NAMESPACE} -o jsonpath='{.data.aws_access_key_id}' 2>/dev/null)
CURRENT_SECRET_KEY=$(oc get secret ${AWS_CREDENTIALS_SECRET} \
  -n ${AWS_CREDENTIALS_NAMESPACE} -o jsonpath='{.data.aws_secret_access_key}' 2>/dev/null)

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
# STEP 1.5: Auto-discover clusters with mismatched credentials
# ═══════════════════════════════════════════════════════════════════════

if [ "$AUTO_DISCOVER" = true ]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "STEP 1.5: Auto-discovering clusters with credential mismatches"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    
    log_info "Scanning all clusterclaims in ${CLUSTER_CLAIMS_NAMESPACE}..."
    
    MISMATCHED_CLUSTERS=()
    
    # Get all clusterclaims and check their credentials
    while IFS='|' read -r claim_name namespace; do
        if [ -z "$namespace" ] || [ "$namespace" = "null" ]; then
            continue
        fi
        
        # Check if clusterdeployment exists
        if ! oc get clusterdeployment -n "$namespace" "$namespace" &>/dev/null; then
            continue
        fi
        
        # Get the AWS creds secret name
        cred_secret=$(oc get clusterdeployment -n "$namespace" "$namespace" \
            -o jsonpath='{.spec.platform.aws.credentialsSecretRef.name}' 2>/dev/null)
        
        if [ -z "$cred_secret" ]; then
            continue
        fi
        
        # Get the cluster's access key
        cluster_key=$(oc get secret -n "$namespace" "$cred_secret" \
            -o jsonpath='{.data.aws_access_key_id}' 2>/dev/null)
        
        if [ -z "$cluster_key" ]; then
            continue
        fi
        
        # Compare credentials
        if [ "$cluster_key" != "$CURRENT_ACCESS_KEY" ]; then
            MISMATCHED_CLUSTERS+=("$namespace")
            echo "  ❌ Found: $claim_name (namespace: $namespace)"
        fi
    done < <(oc get clusterclaim.hive -n ${CLUSTER_CLAIMS_NAMESPACE} -o json 2>/dev/null | \
             jq -r '.items[] | "\(.metadata.name)|\(.spec.namespace // "")"')
    
    if [ ${#MISMATCHED_CLUSTERS[@]} -eq 0 ]; then
        log_success "No clusters with mismatched credentials found!"
        echo ""
        echo "All clusters are using the correct credentials."
        exit 0
    fi
    
    echo ""
    log_success "Found ${#MISMATCHED_CLUSTERS[@]} cluster(s) with mismatched credentials"
    echo ""
    
    # Use discovered clusters
    CLUSTERS_TO_FIX=("${MISMATCHED_CLUSTERS[@]}")
elif [ -n "$SPECIFIC_CLUSTERS" ]; then
    # Use specified clusters
    read -ra CLUSTERS_TO_FIX <<< "$SPECIFIC_CLUSTERS"
    log_info "Using specified clusters: ${SPECIFIC_CLUSTERS}"
    echo ""
else
    log_error "Either --auto-discover or --clusters must be specified"
    echo "Use --help for usage information"
    exit 1
fi

# ═══════════════════════════════════════════════════════════════════════
# STEP 2: Show credential comparison
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 2: Current credential status"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

for cluster in "${CLUSTERS_TO_FIX[@]}"; do
  cred_secret=$(oc get clusterdeployment -n "$cluster" "$cluster" \
    -o jsonpath='{.spec.platform.aws.credentialsSecretRef.name}' 2>/dev/null)
  
  if [ -z "$cred_secret" ]; then
    log_warning "Could not find credential secret for $cluster"
    continue
  fi
  
  OLD_ACCESS_KEY=$(oc get secret "$cred_secret" -n "$cluster" \
    -o jsonpath='{.data.aws_access_key_id}' 2>/dev/null | base64 -d 2>/dev/null)
  
  echo "Cluster: $cluster"
  echo "  Secret: $cred_secret"
  echo "  Old: $OLD_ACCESS_KEY"
  echo "  New: $ACCESS_KEY_DECODED"
  
  if [ "$OLD_ACCESS_KEY" = "$ACCESS_KEY_DECODED" ]; then
    echo "  Status: ✅ Already synced"
  else
    echo "  Status: ❌ Needs update"
  fi
  echo ""
done

# Confirmation prompt
if [ "$NO_INTERACTIVE" = false ]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    log_info "Found ${#CLUSTERS_TO_FIX[@]} cluster(s) to update"
    echo ""
    if [ "$DRY_RUN" = false ]; then
        read -p "Press Enter to continue or Ctrl+C to cancel..."
    fi
    echo ""
fi

# ═══════════════════════════════════════════════════════════════════════
# STEP 3: Sync credentials to cluster namespaces
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 3: Syncing credentials to cluster namespaces"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

SYNC_SUCCESS=0
SYNC_FAILED=0

for cluster in "${CLUSTERS_TO_FIX[@]}"; do
  log_info "Updating credentials for $cluster..."
  
  cred_secret=$(oc get clusterdeployment -n "$cluster" "$cluster" \
    -o jsonpath='{.spec.platform.aws.credentialsSecretRef.name}' 2>/dev/null)
  
  if [ -z "$cred_secret" ]; then
    log_error "Could not find credential secret for $cluster"
    SYNC_FAILED=$((SYNC_FAILED + 1))
    continue
  fi
  
  if [ "$DRY_RUN" = true ]; then
    log_info "[DRY RUN] Would patch secret $cred_secret in namespace $cluster"
    SYNC_SUCCESS=$((SYNC_SUCCESS + 1))
  else
    # Patch the secret with new credentials
    if oc patch secret "$cred_secret" -n "$cluster" -p "{\"data\":{\"aws_access_key_id\":\"$CURRENT_ACCESS_KEY\",\"aws_secret_access_key\":\"$CURRENT_SECRET_KEY\"}}" 2>/dev/null; then
      log_success "Credentials synced for $cluster"
      SYNC_SUCCESS=$((SYNC_SUCCESS + 1))
    else
      log_error "Failed to patch secret for $cluster"
      SYNC_FAILED=$((SYNC_FAILED + 1))
    fi
  fi
done

echo ""
if [ $SYNC_FAILED -eq 0 ]; then
  log_success "All credentials synced! ($SYNC_SUCCESS/$SYNC_SUCCESS)"
else
  log_warning "Synced $SYNC_SUCCESS credentials, $SYNC_FAILED failed"
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# STEP 4: Trigger Hive to retry deprovision
# ═══════════════════════════════════════════════════════════════════════

if [ "$DRY_RUN" = false ]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "STEP 4: Triggering Hive to retry deprovision"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    log_info "Annotating ClusterDeployments and ClusterDeprovisions to trigger retry..."
    echo ""

    for cluster in "${CLUSTERS_TO_FIX[@]}"; do
      log_info "Triggering reconciliation for $cluster..."
      
      TIMESTAMP=$(date +%s)
      
      # Annotate ClusterDeployment to trigger retry
      if oc annotate clusterdeployment.hive "$cluster" -n "$cluster" \
        "hive.openshift.io/reconcile-${TIMESTAMP}=true" --overwrite &>/dev/null; then
        echo "  ✓ ClusterDeployment annotated"
      fi
      
      # Annotate ClusterDeprovision if it exists
      if oc get clusterdeprovision -n "$cluster" "$cluster" &>/dev/null; then
        if oc annotate clusterdeprovision "$cluster" -n "$cluster" \
          "hive.openshift.io/reconcile-${TIMESTAMP}=true" --overwrite &>/dev/null; then
          echo "  ✓ ClusterDeprovision annotated"
        fi
      fi
      
      log_success "Reconciliation triggered for $cluster"
    done

    echo ""
    log_success "All clusters annotated. Hive should retry deprovision soon."
    echo ""
fi

# ═══════════════════════════════════════════════════════════════════════
# STEP 5: Check ClusterClaim deletion status
# ═══════════════════════════════════════════════════════════════════════

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "STEP 5: Checking ClusterClaim status"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

for cluster in "${CLUSTERS_TO_FIX[@]}"; do
  # Find the clusterclaim name for this namespace
  claim_name=$(oc get clusterclaim.hive -n ${CLUSTER_CLAIMS_NAMESPACE} -o json 2>/dev/null | \
    jq -r ".items[] | select(.spec.namespace == \"$cluster\") | .metadata.name" 2>/dev/null)
  
  if [ -z "$claim_name" ]; then
    log_info "Cluster $cluster: No associated ClusterClaim found"
    continue
  fi
  
  # Check if clusterclaim has deletion timestamp
  deletion_ts=$(oc get clusterclaim.hive "$claim_name" -n ${CLUSTER_CLAIMS_NAMESPACE} \
    -o jsonpath='{.metadata.deletionTimestamp}' 2>/dev/null)
  
  if [ -n "$deletion_ts" ]; then
    echo "  $claim_name: Already marked for deletion"
  else
    echo "  $claim_name: Active (not deleting)"
  fi
done

echo ""

# ═══════════════════════════════════════════════════════════════════════
# STEP 6: Monitor deprovision progress
# ═══════════════════════════════════════════════════════════════════════

if [ "$DRY_RUN" = false ]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "STEP 6: Monitoring deprovision progress"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    log_info "Monitoring clusters for 2 minutes..."
    log_info "Press Ctrl+C to stop monitoring (cleanup will continue in background)"
    echo ""

    monitor_cluster() {
      local cluster=$1
      
      if ! oc get clusterdeployment.hive -n "$cluster" "$cluster" &>/dev/null; then
        echo "  $cluster: ✅ Successfully deleted"
        return 0
      fi
      
      # Check for uninstall pod
      local uninstall_pod=$(oc get pods -n "$cluster" --no-headers 2>/dev/null | grep uninstall | awk '{print $3}')
      if [ -n "$uninstall_pod" ]; then
        echo "  $cluster: 🔄 Deprovisioning ($uninstall_pod)"
        return 1
      fi
      
      # Check DeprovisionLaunchError
      local deprov_status=$(oc get clusterdeployment.hive -n "$cluster" "$cluster" \
        -o jsonpath='{.status.conditions[?(@.type=="DeprovisionLaunchError")].message}' 2>/dev/null)
      
      if [ "$deprov_status" = "Credential check failed" ]; then
        echo "  $cluster: ⏳ Still showing credential error (may need more time)"
      elif [ -n "$deprov_status" ]; then
        echo "  $cluster: ⚠️  $deprov_status"
      else
        echo "  $cluster: 🔄 Deprovisioning in progress..."
      fi
      
      return 1
    }

    # Monitor for 2 minutes
    for i in {1..24}; do
      echo "Check $i/24 ($(date '+%H:%M:%S')):"
      
      all_deleted=true
      for cluster in "${CLUSTERS_TO_FIX[@]}"; do
        if ! monitor_cluster "$cluster"; then
          all_deleted=false
        fi
      done
      
      echo ""
      
      # Check if all are deleted
      if [ "$all_deleted" = true ]; then
        log_success "All clusters successfully deleted!"
        break
      fi
      
      if [ $i -lt 24 ]; then
        sleep 5
      fi
    done
fi

echo ""
echo "═══════════════════════════════════════════════════════════════════════"
echo "✅ CREDENTIAL SYNC COMPLETE"
echo "═══════════════════════════════════════════════════════════════════════"
echo ""
echo "Summary:"
echo "  • Synced current AWS credentials to ${#CLUSTERS_TO_FIX[@]} cluster namespace(s)"
if [ "$DRY_RUN" = false ]; then
    echo "  • Annotated ClusterDeployments to trigger Hive retry"
else
    echo "  • [DRY RUN] No actual changes were made"
fi
echo ""
echo "What happens next:"
echo "  • Hive will detect the updated credentials"
echo "  • Hive will automatically retry deprovision with correct credentials"
echo "  • AWS resources will be cleaned up properly"
echo "  • ClusterDeployments will be removed automatically"
echo ""
echo "To check status manually:"
for cluster in "${CLUSTERS_TO_FIX[@]}"; do
    echo "  oc get clusterdeployment.hive -n $cluster $cluster"
done
echo ""
echo "To check detailed conditions (example):"
if [ ${#CLUSTERS_TO_FIX[@]} -gt 0 ]; then
    echo "  oc describe clusterdeployment.hive -n ${CLUSTERS_TO_FIX[0]} ${CLUSTERS_TO_FIX[0]}"
fi
echo ""
echo "To check uninstall pod logs (example):"
if [ ${#CLUSTERS_TO_FIX[@]} -gt 0 ]; then
    echo "  oc logs -n ${CLUSTERS_TO_FIX[0]} \$(oc get pods -n ${CLUSTERS_TO_FIX[0]} --no-headers | grep uninstall | awk '{print \$1}')"
fi
echo ""

