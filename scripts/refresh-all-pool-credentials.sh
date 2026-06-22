#!/usr/bin/env bash

# Refresh all ClusterPool credentials
# Based on: https://github.com/openshift/hive/blob/master/hack/refresh-clusterpool-creds.sh

set -e -o pipefail

NAMESPACE="acm-observability-usa"

# Dynamically discover all cluster pools in the namespace instead of hardcoding
echo "Discovering cluster pools in namespace: $NAMESPACE"
POOLS=()
while IFS= read -r pool; do
    [ -n "$pool" ] && POOLS+=("$pool")
done < <(kubectl get clusterpool -n "$NAMESPACE" --no-headers -o custom-columns=NAME:.metadata.name 2>/dev/null)

if [ ${#POOLS[@]} -eq 0 ]; then
    echo "ERROR: No cluster pools found in namespace $NAMESPACE"
    echo "  Check KUBECONFIG and namespace access."
    exit 1
fi

echo "======================================================"
echo "🔐 Refreshing Credentials for All ClusterPools"
echo "======================================================"
echo ""
echo "Namespace: $NAMESPACE"
echo "Pools to refresh: ${#POOLS[@]}"
echo ""

# Download the official Hive script if not present
SCRIPT_PATH="./refresh-clusterpool-creds.sh"
if [ ! -f "$SCRIPT_PATH" ]; then
    echo "📥 Downloading Hive refresh script..."
    curl -sO https://raw.githubusercontent.com/openshift/hive/master/hack/refresh-clusterpool-creds.sh
    chmod +x refresh-clusterpool-creds.sh
    echo "✅ Downloaded refresh-clusterpool-creds.sh"
    echo ""
fi

# Verify kubeconfig
if [ -z "$KUBECONFIG" ]; then
    echo "Make sure to set KUBECONFIG for your cluster"
    exit 1
fi

echo "Using kubeconfig: $KUBECONFIG"
echo ""

# Verify connectivity
if ! kubectl get clusterpool -n "$NAMESPACE" &>/dev/null; then
    echo "ERROR: Cannot connect to Kubernetes cluster"
    echo "   Please ensure KUBECONFIG is set correctly"
    exit 1
fi

echo "✅ Connected to cluster"
echo ""
echo "======================================================"
echo "Processing Pools..."
echo "======================================================"
echo ""

SUCCESS_COUNT=0
FAILED_COUNT=0
TOTAL_CLUSTERS_REFRESHED=0

for POOL in "${POOLS[@]}"; do
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "🔄 Processing Pool: $POOL"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    
    # Check if pool exists
    if ! kubectl get clusterpool -n "$NAMESPACE" "$POOL" &>/dev/null; then
        echo "⚠️  Pool $POOL not found. Skipping."
        echo ""
        continue
    fi
    
    # Count clusters in pool
    CLUSTER_COUNT=$(kubectl get cd -A \
        -l "hive.openshift.io/clusterpool-namespace=$NAMESPACE,hive.openshift.io/clusterpool-name=$POOL" \
        --no-headers 2>/dev/null | wc -l | tr -d ' ')
    
    echo "Clusters in pool: $CLUSTER_COUNT"
    
    if [ "$CLUSTER_COUNT" -eq 0 ]; then
        echo "✅ No clusters to refresh in this pool"
        echo ""
        continue
    fi
    
    # Run the refresh script
    echo "Running: ./refresh-clusterpool-creds.sh $NAMESPACE $POOL"
    echo ""
    
    if ./refresh-clusterpool-creds.sh "$NAMESPACE" "$POOL"; then
        echo ""
        echo "✅ SUCCESS: Refreshed $CLUSTER_COUNT clusters in pool $POOL"
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
        TOTAL_CLUSTERS_REFRESHED=$((TOTAL_CLUSTERS_REFRESHED + CLUSTER_COUNT))
    else
        echo ""
        echo "❌ FAILED: Error refreshing pool $POOL"
        FAILED_COUNT=$((FAILED_COUNT + 1))
    fi
    
    echo ""
    sleep 2
done

echo "======================================================"
echo "📊 FINAL SUMMARY"
echo "======================================================"
echo ""
echo "Total Pools Processed: ${#POOLS[@]}"
echo "✅ Successfully Refreshed: $SUCCESS_COUNT pools"
echo "❌ Failed: $FAILED_COUNT pools"
echo "📦 Total Clusters Refreshed: $TOTAL_CLUSTERS_REFRESHED"
echo ""

if [ $FAILED_COUNT -eq 0 ]; then
    echo "🎉 All pools refreshed successfully!"
    exit 0
else
    echo "⚠️  Some pools failed to refresh. Please review the output above."
    exit 1
fi

