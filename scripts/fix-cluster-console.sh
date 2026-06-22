#!/usr/bin/env bash
# =============================================================================
# FIX CLUSTER CONSOLE ACCESSIBILITY (POST-HIBERNATION)
# =============================================================================
# Diagnoses and fixes a cluster console that is timing out / unreachable.
# The most common cause after a Hive hibernation/resume is that the kubelet's
# TLS certificates have expired and the resulting pending CSRs block the
# ingress router, which causes the AWS ELB health check to fail.
#
# Failure chain:
#   Hibernation resume
#   -> kubelet submits new CSRs (stuck Pending)
#   -> kubelet port 10250 returns TLS errors
#   -> router pod stuck in ContainerCreating (can't mount secrets)
#   -> Classic ELB health check (HTTP:<healthCheckNodePort>/healthz) fails
#   -> ELB marks instance OutOfService
#   -> *.apps.<cluster>.<base-domain> → timeout
#
# Usage:
#   ./fix-cluster-console.sh --cluster <cluster-name> [options]
#
#   # Example — diagnose and fix:
#   ./fix-cluster-console.sh --cluster <cluster-name>
#
#   # Diagnose only (no changes):
#   ./fix-cluster-console.sh --cluster <cluster-name> --dry-run
#
# Options:
#   --cluster NAME     ClusterDeployment name (also the namespace)  [required]
#   --namespace NS     Namespace to read cluster secrets from
#                      (defaults to the cluster name)
#   --kubeconfig PATH  Path to the management cluster kubeconfig
#                      (default: $KUBECONFIG, then $HOME/.kube/config)
#   --region REGION    AWS region (default: auto-detected from ClusterDeployment)
#   --dry-run          Diagnose only — print findings, make no changes
#   --no-interactive   Skip confirmation prompts (useful for scripting)
#   -h, --help         Show this help
# =============================================================================

set -euo pipefail

# ── Colours ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
log_ok()      { echo -e "${GREEN}[OK]${NC}   $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $*"; }
log_step()    { echo -e "\n${BOLD}━━━ $* ━━━${NC}"; }
log_fix()     { echo -e "${GREEN}[FIX]${NC}  $*"; }
log_dryrun()  { echo -e "${YELLOW}[DRY-RUN]${NC} $*"; }

# ── Defaults ──────────────────────────────────────────────────────────────────
CLUSTER_NAME=""
CLUSTER_NS=""
# Prefer explicit $KUBECONFIG, then the conventional collective path if it
# exists, otherwise fall back to the standard ~/.kube/config location.
if [[ -n "${KUBECONFIG:-}" ]]; then
  COLLECTIVE="$KUBECONFIG"
elif [[ -f "${HOME}/collective" ]]; then
  COLLECTIVE="${HOME}/collective"
else
  COLLECTIVE="${HOME}/.kube/config"
fi
REGION=""
DRY_RUN=false
NO_INTERACTIVE=false
TMPDIR_WORK=""

# ── Argument parsing ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case $1 in
    --cluster)       CLUSTER_NAME="$2";     shift 2 ;;
    --namespace)     CLUSTER_NS="$2";       shift 2 ;;
    --kubeconfig)    COLLECTIVE="$2";       shift 2 ;;
    --region)        REGION="$2";           shift 2 ;;
    --dry-run)       DRY_RUN=true;          shift ;;
    --no-interactive) NO_INTERACTIVE=true;  shift ;;
    -h|--help)
      sed -n '2,/^# =\+$/p' "$0" | grep '^#' | sed 's/^# \?//'
      exit 0
      ;;
    *) log_error "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "$CLUSTER_NAME" ]]; then
  log_error "--cluster is required"
  echo "Usage: $0 --cluster <cluster-name> [--dry-run]"
  exit 1
fi

CLUSTER_NS="${CLUSTER_NS:-$CLUSTER_NAME}"

# ── Tool checks ───────────────────────────────────────────────────────────────
for cmd in oc aws jq curl; do
  if ! command -v "$cmd" &>/dev/null; then
    log_error "Required tool not found: $cmd"
    exit 1
  fi
done

export KUBECONFIG="$COLLECTIVE"

# ── Temp dir ──────────────────────────────────────────────────────────────────
TMPDIR_WORK=$(mktemp -d)
trap 'rm -rf "$TMPDIR_WORK"' EXIT
CLUSTER_KUBECONFIG="$TMPDIR_WORK/cluster.kubeconfig"

# ── Header ────────────────────────────────────────────────────────────────────
echo ""
echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║   Cluster Console Fix — Post-Hibernation Recovery               ║"
echo "╚══════════════════════════════════════════════════════════════════╝"
echo ""
echo "  Cluster:     $CLUSTER_NAME"
echo "  Namespace:   $CLUSTER_NS"
echo "  Kubeconfig:  $COLLECTIVE"
[[ "$DRY_RUN" == true ]] && echo "  Mode:        DRY-RUN (diagnose only, no changes)"
echo ""

ISSUES_FOUND=0
FIXES_APPLIED=0

# =============================================================================
# STEP 1: Verify ClusterDeployment exists and get basic info
# =============================================================================
log_step "STEP 1: ClusterDeployment status"

if ! oc get clusterdeployment.hive "$CLUSTER_NAME" -n "$CLUSTER_NS" &>/dev/null; then
  log_error "ClusterDeployment '$CLUSTER_NAME' not found in namespace '$CLUSTER_NS'"
  exit 1
fi

CD_JSON=$(oc get clusterdeployment.hive "$CLUSTER_NAME" -n "$CLUSTER_NS" -o json)

POWER_STATE=$(echo "$CD_JSON" | jq -r '.spec.powerState // "Unknown"')
PROV_STATUS=$(echo "$CD_JSON" | jq -r '.status.conditions[]? | select(.type=="Provisioned") | .status' 2>/dev/null || echo "Unknown")
READY=$(echo "$CD_JSON"       | jq -r '.status.conditions[]? | select(.type=="Ready") | .status' 2>/dev/null || echo "Unknown")
CONSOLE_URL=$(echo "$CD_JSON" | jq -r '.status.webConsoleURL // "N/A"')
API_URL=$(echo "$CD_JSON"     | jq -r '.status.apiURL // "N/A"')
INFRA_ID=$(echo "$CD_JSON"    | jq -r '.spec.clusterMetadata.infraID // "N/A"')
CRED_SECRET=$(echo "$CD_JSON" | jq -r '.spec.platform.aws.credentialsSecretRef.name')
ADMIN_KC_SECRET=$(echo "$CD_JSON" | jq -r '.spec.clusterMetadata.adminKubeconfigSecretRef.name')

# Auto-detect region if not supplied
if [[ -z "$REGION" ]]; then
  REGION=$(echo "$CD_JSON" | jq -r '.spec.platform.aws.region // empty')
  if [[ -z "$REGION" ]]; then
    log_error "Could not detect AWS region from ClusterDeployment. Use --region to specify it."
    exit 1
  fi
fi

log_info "Power state:      $POWER_STATE"
log_info "Provisioned:      $PROV_STATUS"
log_info "Ready:            $READY"
log_info "Infra ID:         $INFRA_ID"
log_info "Console URL:      $CONSOLE_URL"
log_info "API URL:          $API_URL"
log_info "AWS Region:       $REGION"

# =============================================================================
# STEP 2: Fetch AWS credentials and cluster kubeconfig
# =============================================================================
log_step "STEP 2: Fetching credentials"

log_info "Reading AWS credentials from secret: $CRED_SECRET"
AWS_KEY=$(oc get secret "$CRED_SECRET" -n "$CLUSTER_NS" \
  -o jsonpath='{.data.aws_access_key_id}' | base64 -d | tr -d '\n')
AWS_SECRET=$(oc get secret "$CRED_SECRET" -n "$CLUSTER_NS" \
  -o jsonpath='{.data.aws_secret_access_key}' | base64 -d | tr -d '\n')

if [[ -z "$AWS_KEY" || -z "$AWS_SECRET" ]]; then
  log_error "Could not read AWS credentials from $CRED_SECRET"
  exit 1
fi
log_ok "AWS credentials loaded (key: ${AWS_KEY:0:4}...)"

log_info "Fetching cluster kubeconfig from secret: $ADMIN_KC_SECRET"
oc get secret "$ADMIN_KC_SECRET" -n "$CLUSTER_NS" \
  -o jsonpath='{.data.kubeconfig}' | base64 -d > "$CLUSTER_KUBECONFIG"
log_ok "Cluster kubeconfig saved to $CLUSTER_KUBECONFIG"

export AWS_ACCESS_KEY_ID="$AWS_KEY"
export AWS_SECRET_ACCESS_KEY="$AWS_SECRET"
unset AWS_SESSION_TOKEN

# =============================================================================
# STEP 3: Check EC2 instance state
# =============================================================================
log_step "STEP 3: EC2 instance state"

INSTANCE_JSON=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
            "Name=instance-state-name,Values=running,stopped,pending" \
  --query 'Reservations[].Instances[].[InstanceId,InstanceType,State.Name,PublicIpAddress,PrivateIpAddress]' \
  --output json 2>/dev/null)

INSTANCE_COUNT=$(echo "$INSTANCE_JSON" | jq 'length')

if [[ "$INSTANCE_COUNT" -eq 0 ]]; then
  log_error "No running/stopped EC2 instances found for infra ID: $INFRA_ID"
  log_error "Cluster may be fully stopped or deprovisioned. Exiting."
  exit 1
fi

echo "$INSTANCE_JSON" | jq -r '.[] | "  \(.[0])  \(.[1])  state:\(.[2])  public:\(.[3] // "none")  private:\(.[4])"'

INSTANCE_ID=$(echo "$INSTANCE_JSON" | jq -r '.[0][0]')
INSTANCE_STATE=$(echo "$INSTANCE_JSON" | jq -r '.[0][2]')

if [[ "$INSTANCE_STATE" != "running" ]]; then
  log_error "Instance $INSTANCE_ID is in state '$INSTANCE_STATE' — must be running first."
  exit 1
fi
log_ok "Instance $INSTANCE_ID is running"

# =============================================================================
# STEP 4: Check Classic ELB (apps ingress) health
# =============================================================================
log_step "STEP 4: Ingress ELB health check"

# Find the Classic ELB for this cluster (*.apps.*)
APPS_ELB=$(aws elb describe-load-balancers --region "$REGION" --output json 2>/dev/null | \
  jq -r --arg iid "$INSTANCE_ID" \
    '.LoadBalancerDescriptions[] | select(.Instances[].InstanceId == $iid) | .LoadBalancerName' \
  | head -1)

ELB_STATUS="unknown"
ELB_HEALTH_CHECK=""

if [[ -z "$APPS_ELB" ]]; then
  log_warn "No Classic ELB found with instance $INSTANCE_ID — may be NLB-only or already healthy"
else
  ELB_INSTANCE_HEALTH=$(aws elb describe-instance-health --region "$REGION" \
    --load-balancer-name "$APPS_ELB" --output json 2>/dev/null | \
    jq -r '.InstanceStates[0] | "\(.State) (\(.ReasonCode): \(.Description))"')
  ELB_STATUS=$(aws elb describe-instance-health --region "$REGION" \
    --load-balancer-name "$APPS_ELB" --output json 2>/dev/null | \
    jq -r '.InstanceStates[0].State')
  ELB_HEALTH_CHECK=$(aws elb describe-load-balancers --region "$REGION" \
    --load-balancer-names "$APPS_ELB" --output json 2>/dev/null | \
    jq -r '.LoadBalancerDescriptions[0].HealthCheck.Target')

  log_info "ELB name:          $APPS_ELB"
  log_info "Health check:      $ELB_HEALTH_CHECK"
  log_info "Instance health:   $ELB_INSTANCE_HEALTH"

  if [[ "$ELB_STATUS" == "InService" ]]; then
    log_ok "ELB instance is InService"
  else
    log_warn "ELB instance is OutOfService — console traffic is being dropped"
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  fi
fi

# =============================================================================
# STEP 5: Check for pending Certificate Signing Requests
# =============================================================================
log_step "STEP 5: Pending CSRs (kubelet certificate rotation)"

PENDING_CSRS=$(KUBECONFIG="$CLUSTER_KUBECONFIG" oc get csr --no-headers 2>/dev/null | \
  awk '$NF=="Pending" {print $1}')
PENDING_COUNT=$(echo "$PENDING_CSRS" | grep -c '\S' || true)

if [[ "$PENDING_COUNT" -eq 0 ]]; then
  log_ok "No pending CSRs"
else
  log_warn "Found $PENDING_COUNT pending CSR(s):"
  echo "$PENDING_CSRS" | while read -r csr; do
    KUBECONFIG="$CLUSTER_KUBECONFIG" oc get csr "$csr" --no-headers 2>/dev/null | \
      awk '{printf "  %s  signer:%s  requestor:%s\n", $1, $4, $3}'
  done
  ISSUES_FOUND=$((ISSUES_FOUND + 1))

  if [[ "$DRY_RUN" == true ]]; then
    log_dryrun "Would approve: $PENDING_CSRS"
  else
    log_fix "Approving $PENDING_COUNT pending CSR(s)..."
    # shellcheck disable=SC2086
    KUBECONFIG="$CLUSTER_KUBECONFIG" oc adm certificate approve $PENDING_CSRS
    log_ok "CSRs approved"
    FIXES_APPLIED=$((FIXES_APPLIED + 1))

    # Wait briefly for kubelet to pick up new certs, then re-check for
    # serving CSRs which appear after client CSRs are approved.
    log_info "Waiting 15s for kubelet to reconnect and submit serving CSRs..."
    sleep 15

    SERVING_CSRS=$(KUBECONFIG="$CLUSTER_KUBECONFIG" oc get csr --no-headers 2>/dev/null | \
      awk '$4~/kubelet-serving/ && $NF=="Pending" {print $1}')
    SERVING_COUNT=$(echo "$SERVING_CSRS" | grep -c '\S' || true)

    if [[ "$SERVING_COUNT" -gt 0 ]]; then
      log_fix "Approving $SERVING_COUNT kubelet serving CSR(s)..."
      # shellcheck disable=SC2086
      KUBECONFIG="$CLUSTER_KUBECONFIG" oc adm certificate approve $SERVING_CSRS
      log_ok "Serving CSRs approved"
      FIXES_APPLIED=$((FIXES_APPLIED + 1))
    fi
  fi
fi

# =============================================================================
# STEP 6: Check router pod status
# =============================================================================
log_step "STEP 6: Ingress router pod"

ROUTER_POD=$(KUBECONFIG="$CLUSTER_KUBECONFIG" oc get pods -n openshift-ingress \
  -l app=router --no-headers 2>/dev/null | head -1)
ROUTER_NAME=$(echo "$ROUTER_POD" | awk '{print $1}')
ROUTER_STATUS=$(echo "$ROUTER_POD" | awk '{print $3}')
ROUTER_RESTARTS=$(echo "$ROUTER_POD" | awk '{print $4}')

if [[ -z "$ROUTER_NAME" ]]; then
  log_warn "No router pod found in openshift-ingress"
  ISSUES_FOUND=$((ISSUES_FOUND + 1))
else
  log_info "Router pod:    $ROUTER_NAME"
  log_info "Status:        $ROUTER_STATUS"
  log_info "Restarts:      $ROUTER_RESTARTS"

  NEED_ROUTER_RESTART=false

  if [[ "$ROUTER_STATUS" != "Running" ]]; then
    log_warn "Router pod is not Running (status: $ROUTER_STATUS)"
    NEED_ROUTER_RESTART=true
    ISSUES_FOUND=$((ISSUES_FOUND + 1))
  else
    # Even if Running, verify we can reach port 10250 (kubelet) for exec/logs.
    # A TLS error here means serving certs still propagating.
    if ! KUBECONFIG="$CLUSTER_KUBECONFIG" oc logs "$ROUTER_NAME" \
        -n openshift-ingress --tail=1 &>/dev/null 2>&1; then
      log_warn "Cannot stream router logs — kubelet TLS may still be propagating"
      # Don't force restart just for this; certs need a moment
    else
      log_ok "Router pod is Running and accessible"
    fi
  fi

  if [[ "$NEED_ROUTER_RESTART" == true ]]; then
    if [[ "$DRY_RUN" == true ]]; then
      log_dryrun "Would delete stuck router pod: $ROUTER_NAME"
    else
      log_fix "Deleting stuck router pod $ROUTER_NAME to trigger fresh start..."
      KUBECONFIG="$CLUSTER_KUBECONFIG" oc delete pod "$ROUTER_NAME" \
        -n openshift-ingress --grace-period=0 2>/dev/null || true
      log_ok "Router pod deleted — deployment will recreate it"
      FIXES_APPLIED=$((FIXES_APPLIED + 1))

      log_info "Waiting 30s for new router pod to start..."
      sleep 30

      NEW_ROUTER=$(KUBECONFIG="$CLUSTER_KUBECONFIG" oc get pods -n openshift-ingress \
        -l app=router --no-headers 2>/dev/null | head -1)
      log_info "New router pod: $(echo "$NEW_ROUTER" | awk '{print $1, $3}')"
    fi
  fi
fi

# =============================================================================
# STEP 7: Re-check ELB health after fixes
# =============================================================================
log_step "STEP 7: ELB health re-check"

if [[ -n "$APPS_ELB" && "$DRY_RUN" == false && "$FIXES_APPLIED" -gt 0 ]]; then
  log_info "Waiting 20s for ELB health check to cycle (interval: 5s, threshold: 2)..."
  sleep 20

  NEW_ELB_STATUS=$(aws elb describe-instance-health --region "$REGION" \
    --load-balancer-name "$APPS_ELB" --output json 2>/dev/null | \
    jq -r '.InstanceStates[0].State')
  NEW_ELB_DETAIL=$(aws elb describe-instance-health --region "$REGION" \
    --load-balancer-name "$APPS_ELB" --output json 2>/dev/null | \
    jq -r '.InstanceStates[0] | "\(.State) (\(.ReasonCode): \(.Description))"')

  log_info "ELB instance health: $NEW_ELB_DETAIL"

  if [[ "$NEW_ELB_STATUS" == "InService" ]]; then
    log_ok "ELB is now InService"
  else
    log_warn "ELB still OutOfService — may need a few more seconds, or router pod may still be starting"
  fi
elif [[ -n "$APPS_ELB" ]]; then
  log_info "Skipping re-check (dry-run or no fixes applied)"
fi

# =============================================================================
# STEP 8: Console connectivity test
# =============================================================================
log_step "STEP 8: Console connectivity"

if [[ -n "$CONSOLE_URL" && "$CONSOLE_URL" != "N/A" ]]; then
  log_info "Testing: $CONSOLE_URL"

  HTTP_CODE=$(curl -sk --connect-timeout 10 -o /dev/null -w "%{http_code}" "$CONSOLE_URL" 2>/dev/null || echo "000")

  if [[ "$HTTP_CODE" == "200" || "$HTTP_CODE" == "301" || "$HTTP_CODE" == "302" ]]; then
    log_ok "Console is responding (HTTP $HTTP_CODE)"
  elif [[ "$HTTP_CODE" == "000" ]]; then
    log_warn "Console is not responding (connection timeout/refused)"
    if [[ "$DRY_RUN" == false && "$FIXES_APPLIED" -gt 0 ]]; then
      log_info "ELB health checks cycle every 5s — wait 30s more and retry manually:"
      echo "  curl -sk -o /dev/null -w '%{http_code}' $CONSOLE_URL"
    fi
  else
    log_info "Console returned HTTP $HTTP_CODE"
  fi
else
  log_warn "No console URL in ClusterDeployment status — skipping connectivity test"
fi

# =============================================================================
# Summary
# =============================================================================
echo ""
echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║   Summary                                                       ║"
echo "╚══════════════════════════════════════════════════════════════════╝"
echo ""
echo "  Issues found:   $ISSUES_FOUND"
echo "  Fixes applied:  $FIXES_APPLIED"
echo ""

if [[ "$ISSUES_FOUND" -eq 0 ]]; then
  log_ok "No issues detected — cluster console should be accessible"
elif [[ "$DRY_RUN" == true ]]; then
  log_warn "Dry-run complete. Re-run without --dry-run to apply fixes."
elif [[ "$FIXES_APPLIED" -gt 0 ]]; then
  log_ok "Fixes applied. If the console is still unreachable, wait 30s and re-run."
else
  log_warn "Issues detected but no automatic fixes were possible. Manual intervention required."
fi

echo ""
echo "  Console URL: $CONSOLE_URL"
echo ""
echo "  Manual verification:"
echo "    curl -sk -o /dev/null -w '%{http_code}' $CONSOLE_URL"
echo ""
echo "  Check CSR status:"
echo "    KUBECONFIG=$CLUSTER_KUBECONFIG oc get csr"
echo ""
echo "  Check router pod:"
echo "    KUBECONFIG=$CLUSTER_KUBECONFIG oc get pods -n openshift-ingress"
echo ""
