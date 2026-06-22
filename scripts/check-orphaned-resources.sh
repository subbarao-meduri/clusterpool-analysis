#!/usr/bin/env bash
# =============================================================================
# CHECK ORPHANED AWS RESOURCES
# =============================================================================
# Scans AWS for resources tagged with kubernetes.io/cluster/* that do not
# correspond to any active Hive ClusterDeployment. Reports orphaned VPCs,
# NAT Gateways, EIPs, instances, and estimated monthly cost.
#
# Usage:
#   ./check-orphaned-resources.sh [options]
#
# Options:
#   --region REGION     AWS region to scan (default: us-east-1)
#   --cleanup           Run hiveutil to clean up orphaned resources
#   --dry-run           Show what would be cleaned without acting
#   --subnet SUBNET_ID  (accepted for compat with daily-vpc-health-check.sh, unused)
#   -h, --help          Show help
# =============================================================================

set -e -o pipefail

REGION="${AWS_PRIMARY_REGION:-us-east-1}"
CLEANUP=false
DRY_RUN=false
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HIVEUTIL="${HIVEUTIL_PATH:-${HOME}/go/bin/hiveutil}"
KUBECONFIG="${KUBECONFIG:-${HOME}/collective}"
export KUBECONFIG

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[OK]${NC} $1"; }
log_warning() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1"; }

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --region)  REGION="$2"; shift 2 ;;
        --cleanup) CLEANUP=true; shift ;;
        --dry-run) DRY_RUN=true; shift ;;
        --subnet)  shift 2 ;; # accepted for compat, unused
        -h|--help)
            echo "Usage: $0 [--region REGION] [--cleanup] [--dry-run]"
            exit 0
            ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

# Load AWS credentials if not already set
if [ -z "$AWS_ACCESS_KEY_ID" ] || [ -z "$AWS_SECRET_ACCESS_KEY" ]; then
    CREDS_NS="${AWS_CREDENTIALS_NAMESPACE:-acm-observability-usa}"
    CREDS_SECRET="${AWS_CREDENTIALS_SECRET:-acm-observability-usa-dev07-aws-creds}"
    export AWS_ACCESS_KEY_ID=$(oc get secret "$CREDS_SECRET" -n "$CREDS_NS" \
        -o jsonpath='{.data.aws_access_key_id}' | base64 --decode)
    export AWS_SECRET_ACCESS_KEY=$(oc get secret "$CREDS_SECRET" -n "$CREDS_NS" \
        -o jsonpath='{.data.aws_secret_access_key}' | base64 --decode)
    unset AWS_SESSION_TOKEN
fi

# Verify tools
for cmd in aws oc jq; do
    if ! command -v "$cmd" &>/dev/null; then
        log_error "Required tool not found: $cmd"
        exit 1
    fi
done

echo "============================================================"
echo "  Orphaned AWS Resource Scanner"
echo "  Region: $REGION"
echo "  Date:   $(date '+%Y-%m-%d %H:%M:%S')"
echo "============================================================"
echo ""

# ── Step 1: Get all kubernetes-tagged VPC infra IDs ──────────────────────────
log_info "Scanning VPCs with kubernetes cluster tags..."
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

aws ec2 describe-vpcs --region "$REGION" \
    --query 'Vpcs[].{VpcId:VpcId,Tags:Tags[?starts_with(Key,`kubernetes.io/cluster/`)]}' \
    --output json 2>/dev/null | \
    jq -r '.[] | select(.Tags | length > 0) | .Tags[0].Key' | \
    sed 's|kubernetes.io/cluster/||' | sort -u > "$TMPDIR/vpc_infra_ids.txt"

VPC_TAGGED=$(wc -l < "$TMPDIR/vpc_infra_ids.txt" | tr -d ' ')
log_info "Found $VPC_TAGGED VPCs with kubernetes cluster tags"

# ── Step 2: Get active Hive cluster infra IDs ────────────────────────────────
log_info "Querying active Hive ClusterDeployments..."
oc get clusterdeployment.hive -A \
    -o jsonpath='{range .items[*]}{.spec.clusterMetadata.infraID}{"\n"}{end}' 2>/dev/null | \
    grep -v '^$' | sort -u > "$TMPDIR/active_infra_ids.txt"

ACTIVE=$(wc -l < "$TMPDIR/active_infra_ids.txt" | tr -d ' ')
log_info "Found $ACTIVE active Hive clusters"

# ── Step 3: Find orphaned infra IDs ──────────────────────────────────────────
comm -23 "$TMPDIR/vpc_infra_ids.txt" "$TMPDIR/active_infra_ids.txt" > "$TMPDIR/orphaned.txt"
ORPHANED=$(wc -l < "$TMPDIR/orphaned.txt" | tr -d ' ')

if [ "$ORPHANED" -eq 0 ]; then
    log_success "No orphaned clusters found"
    exit 0
fi

log_warning "Found $ORPHANED orphaned clusters"
echo ""

# ── Step 4: Assess resources in each orphaned cluster ────────────────────────
echo "------------------------------------------------------------"
echo "  Orphaned Resource Details"
echo "------------------------------------------------------------"

TOTAL_NATS=0
TOTAL_EIPS=0
TOTAL_INSTANCES=0
TOTAL_LBS=0

# Build VPC-to-infraID map
declare -A VPC_MAP
while read -r infra_id; do
    vpc=$(aws ec2 describe-vpcs --region "$REGION" \
        --filters "Name=tag:kubernetes.io/cluster/${infra_id},Values=owned" \
        --query 'Vpcs[0].VpcId' --output text 2>/dev/null)
    [ "$vpc" = "None" ] || [ -z "$vpc" ] && continue
    VPC_MAP["$infra_id"]="$vpc"
done < "$TMPDIR/orphaned.txt"

for infra_id in "${!VPC_MAP[@]}"; do
    vpc="${VPC_MAP[$infra_id]}"

    # Count resources
    nats=$(aws ec2 describe-nat-gateways --region "$REGION" \
        --filter "Name=vpc-id,Values=$vpc" "Name=state,Values=available" \
        --query 'length(NatGateways)' --output text 2>/dev/null)
    instances=$(aws ec2 describe-instances --region "$REGION" \
        --filters "Name=vpc-id,Values=$vpc" "Name=instance-state-name,Values=running,stopped,pending" \
        --query 'length(Reservations[].Instances[])' --output text 2>/dev/null)

    nats=${nats:-0}
    instances=${instances:-0}

    TOTAL_NATS=$((TOTAL_NATS + nats))
    TOTAL_INSTANCES=$((TOTAL_INSTANCES + instances))
    # Each NAT gateway has an EIP
    TOTAL_EIPS=$((TOTAL_EIPS + nats))

    status=""
    [ "$instances" -gt 0 ] && status="INSTANCES:$instances "
    [ "$nats" -gt 0 ] && status="${status}NATs:$nats "
    [ -z "$status" ] && status="empty"

    echo "  $infra_id  $vpc  $status"
done

echo ""
echo "------------------------------------------------------------"
echo "  Summary"
echo "------------------------------------------------------------"

# EIP quota check
EIP_TOTAL=$(aws ec2 describe-addresses --region "$REGION" --query 'length(Addresses)' --output text 2>/dev/null)
EIP_UNASSOC=$(aws ec2 describe-addresses --region "$REGION" \
    --query 'length(Addresses[?AssociationId==`null`])' --output text 2>/dev/null)
EIP_QUOTA="${EIP_QUOTA:-300}"

echo ""
echo "  Orphaned clusters:      $ORPHANED"
echo "  Orphaned NAT Gateways:  $TOTAL_NATS"
echo "  Orphaned EIPs (on NAT): $TOTAL_EIPS"
echo "  Orphaned instances:     $TOTAL_INSTANCES"
echo "  Unassociated EIPs:      $EIP_UNASSOC"
echo ""
echo "  EIP usage: $EIP_TOTAL / $EIP_QUOTA ($(( EIP_TOTAL * 100 / EIP_QUOTA ))%)"
echo ""

# Cost estimates
NAT_COST=$(echo "$TOTAL_NATS * 0.045 * 24 * 30" | bc 2>/dev/null || echo "N/A")
EIP_COST=$(echo "$EIP_UNASSOC * 0.005 * 24 * 30" | bc 2>/dev/null || echo "N/A")
echo "  Estimated monthly waste:"
echo "    NAT Gateways:      \$$NAT_COST"
echo "    Unassociated EIPs: \$$EIP_COST"
echo ""

# Set exit code based on severity
EXIT_CODE=0
if [ "$ORPHANED" -gt 0 ]; then
    EXIT_CODE=1
fi
if [ "$EIP_TOTAL" -ge "${EIP_CRITICAL_THRESHOLD:-270}" ]; then
    log_error "CRITICAL: EIP usage at ${EIP_TOTAL}/${EIP_QUOTA} (>= critical threshold)"
    EXIT_CODE=2
elif [ "$EIP_TOTAL" -ge "${EIP_WARNING_THRESHOLD:-240}" ]; then
    log_warning "WARNING: EIP usage at ${EIP_TOTAL}/${EIP_QUOTA} (>= warning threshold)"
fi

# ── Step 5: Cleanup (if requested) ───────────────────────────────────────────
if [ "$CLEANUP" = true ]; then
    echo ""
    echo "------------------------------------------------------------"
    echo "  Cleanup"
    echo "------------------------------------------------------------"
    echo ""

    if [ "$DRY_RUN" = true ]; then
        log_warning "DRY RUN - no changes will be made"
        echo ""
    fi

    # First, release unassociated EIPs (quick win, zero risk)
    if [ "$EIP_UNASSOC" -gt 0 ]; then
        log_info "Releasing $EIP_UNASSOC unassociated EIPs..."
        aws ec2 describe-addresses --region "$REGION" \
            --query 'Addresses[?AssociationId==`null`].AllocationId' --output text | \
            tr '\t' '\n' | while read -r alloc_id; do
            [ -z "$alloc_id" ] && continue
            if [ "$DRY_RUN" = true ]; then
                echo "  [DRY RUN] Would release: $alloc_id"
            else
                if aws ec2 release-address --region "$REGION" --allocation-id "$alloc_id" 2>/dev/null; then
                    echo "  Released: $alloc_id"
                else
                    echo "  Failed:   $alloc_id"
                fi
            fi
        done
        echo ""
    fi

    # Then run hiveutil for each orphaned cluster
    if ! command -v "$HIVEUTIL" &>/dev/null; then
        log_error "hiveutil not found at $HIVEUTIL"
        log_info "Install hiveutil or set HIVEUTIL_PATH"
        exit 1
    fi

    CLEAN_SUCCESS=0
    CLEAN_FAILED=0
    while read -r infra_id; do
        [ -z "$infra_id" ] && continue
        if [ "$DRY_RUN" = true ]; then
            echo "  [DRY RUN] Would deprovision: $infra_id"
            CLEAN_SUCCESS=$((CLEAN_SUCCESS + 1))
        else
            log_info "Deprovisioning: $infra_id"
            if "$HIVEUTIL" aws-tag-deprovision --region "$REGION" \
                "kubernetes.io/cluster/${infra_id}=owned" 2>&1; then
                log_success "Cleaned: $infra_id"
                CLEAN_SUCCESS=$((CLEAN_SUCCESS + 1))
            else
                log_error "Failed: $infra_id"
                CLEAN_FAILED=$((CLEAN_FAILED + 1))
            fi
        fi
    done < "$TMPDIR/orphaned.txt"

    echo ""
    echo "  Cleanup results: $CLEAN_SUCCESS succeeded, $CLEAN_FAILED failed"
fi

exit $EXIT_CODE
