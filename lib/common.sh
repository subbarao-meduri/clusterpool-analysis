#!/bin/bash
#
# common.sh - Common functions and configuration loading for cluster management scripts
#
# This library provides shared functionality for all cluster management scripts.
# Source this file at the beginning of your script with:
#   source "$(dirname "$0")/../lib/common.sh"
#

set -euo pipefail

# Script directory detection
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$(basename "$SCRIPT_DIR")" = "lib" ]; then
  PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
else
  PROJECT_ROOT="$SCRIPT_DIR"
fi

# Colors for output
export RED='\033[0;31m'
export GREEN='\033[0;32m'
export YELLOW='\033[1;33m'
export BLUE='\033[0;34m'
export CYAN='\033[0;36m'
export NC='\033[0m' # No Color

# Logging functions
log_info() {
  echo -e "${BLUE}INFO:${NC} $*"
}

log_success() {
  echo -e "${GREEN}SUCCESS:${NC} $*"
}

log_warning() {
  echo -e "${YELLOW}WARNING:${NC} $*"
}

log_error() {
  echo -e "${RED}ERROR:${NC} $*" >&2
}

log_debug() {
  if [ "${DEBUG:-false}" = "true" ]; then
    echo -e "${CYAN}DEBUG:${NC} $*" >&2
  fi
}

# Load configuration
load_config() {
  local config_file="${PROJECT_ROOT}/config.env"

  if [ -f "$config_file" ]; then
    log_debug "Loading configuration from $config_file"
    # shellcheck disable=SC1090
    source "$config_file"
  else
    log_warning "No config.env found. Using defaults and environment variables."
    log_warning "Copy config.env.example to config.env and customize for your environment."
  fi

  # Set defaults for required variables
  export KUBECONFIG="${KUBECONFIG:-${HOME}/.kube/config}"
  export AWS_PRIMARY_REGION="${AWS_PRIMARY_REGION:-us-east-1}"
  export AWS_SECONDARY_REGION="${AWS_SECONDARY_REGION:-us-east-2}"
  export CLUSTER_CLAIMS_NAMESPACE="${CLUSTER_CLAIMS_NAMESPACE:-default}"
  export AWS_CREDENTIALS_SECRET="${AWS_CREDENTIALS_SECRET:-aws-credentials}"
  export AWS_CREDENTIALS_NAMESPACE="${AWS_CREDENTIALS_NAMESPACE:-default}"
  export ACCOUNT_ID="${ACCOUNT_ID:-my-account}"
  export BASE_DOMAIN="${BASE_DOMAIN:-example.com}"
  export HIVEUTIL_PATH="${HIVEUTIL_PATH:-${HOME}/go/bin/hiveutil}"
  export LOG_DIR="${LOG_DIR:-/tmp/hive-cluster-management}"

  # Create log directory if it doesn't exist
  mkdir -p "$LOG_DIR"

  log_debug "Configuration loaded:"
  log_debug "  KUBECONFIG: $KUBECONFIG"
  log_debug "  AWS_PRIMARY_REGION: $AWS_PRIMARY_REGION"
  log_debug "  CLUSTER_CLAIMS_NAMESPACE: $CLUSTER_CLAIMS_NAMESPACE"
  log_debug "  ACCOUNT_ID: $ACCOUNT_ID"
  log_debug "  BASE_DOMAIN: $BASE_DOMAIN"
}

# Load AWS credentials from Kubernetes secret
load_aws_credentials() {
  # Skip if AWS credentials already set in environment
  if [ -n "${AWS_ACCESS_KEY_ID:-}" ] && [ -n "${AWS_SECRET_ACCESS_KEY:-}" ]; then
    log_info "Using AWS credentials from environment"
    log_success "AWS credentials already set"
    return 0
  fi

  local secret_name="${AWS_CREDENTIALS_SECRET}"
  local secret_namespace="${AWS_CREDENTIALS_NAMESPACE}"

  log_info "Loading AWS credentials from secret: $secret_namespace/$secret_name"

  if ! AWS_ACCESS_KEY_ID=$(kubectl --kubeconfig="$KUBECONFIG" get secret "$secret_name" \
    -n "$secret_namespace" -o jsonpath='{.data.aws_access_key_id}' 2>/dev/null | base64 -d); then
    log_error "Failed to load AWS access key ID from secret"
    log_error "Ensure you have read access to secret '$secret_name' in namespace '$secret_namespace'"
    log_error "Or export AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY environment variables"
    return 1
  fi

  if ! AWS_SECRET_ACCESS_KEY=$(kubectl --kubeconfig="$KUBECONFIG" get secret "$secret_name" \
    -n "$secret_namespace" -o jsonpath='{.data.aws_secret_access_key}' 2>/dev/null | base64 -d); then
    log_error "Failed to load AWS secret access key from secret"
    log_error "Ensure you have read access to secret '$secret_name' in namespace '$secret_namespace'"
    log_error "Or export AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY environment variables"
    return 1
  fi

  export AWS_ACCESS_KEY_ID
  export AWS_SECRET_ACCESS_KEY

  log_success "AWS credentials loaded successfully"
  return 0
}

# Check required commands
check_requirements() {
  local missing_commands=()

  for cmd in "$@"; do
    if ! command -v "$cmd" &> /dev/null; then
      missing_commands+=("$cmd")
    fi
  done

  if [ ${#missing_commands[@]} -gt 0 ]; then
    log_error "Missing required commands: ${missing_commands[*]}"
    log_error "Please install missing dependencies and try again"
    return 1
  fi

  return 0
}

# Verify kubeconfig is valid
verify_kubeconfig() {
  if [ ! -f "$KUBECONFIG" ]; then
    log_error "Kubeconfig file not found: $KUBECONFIG"
    return 1
  fi

  # Try to access a namespace we should have access to (instead of cluster-info which requires admin)
  if ! kubectl --kubeconfig="$KUBECONFIG" get namespace "$CLUSTER_CLAIMS_NAMESPACE" &> /dev/null; then
    log_error "Cannot access namespace $CLUSTER_CLAIMS_NAMESPACE using $KUBECONFIG"
    log_error "Please verify your kubeconfig and permissions"
    return 1
  fi

  log_success "Kubernetes connection verified (namespace: $CLUSTER_CLAIMS_NAMESPACE)"
  return 0
}

# Calculate age of a resource in days
calculate_age_days() {
  local timestamp="$1"
  local created_epoch
  local now_epoch
  local age_days

  created_epoch=$(date -j -f "%Y-%m-%dT%H:%M:%SZ" "$timestamp" "+%s" 2>/dev/null || echo "0")
  now_epoch=$(date "+%s")
  age_days=$(( (now_epoch - created_epoch) / 86400 ))

  echo "$age_days"
}

# Format timestamp for display
format_timestamp() {
  local timestamp="$1"
  date -j -f "%Y-%m-%dT%H:%M:%SZ" "$timestamp" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "$timestamp"
}

# Confirm action with user (unless --yes flag is set)
confirm_action() {
  local message="$1"
  local yes_flag="${YES_FLAG:-false}"

  if [ "$yes_flag" = "true" ]; then
    return 0
  fi

  echo -e "${YELLOW}$message${NC}"
  read -r -p "Are you sure? [y/N] " response
  case "$response" in
    [yY][eE][sS]|[yY])
      return 0
      ;;
    *)
      log_info "Action cancelled"
      return 1
      ;;
  esac
}

# Create timestamped log file
create_log_file() {
  local script_name="$1"
  local timestamp
  timestamp=$(date +"%Y%m%d-%H%M%S")
  local log_file="${LOG_DIR}/${script_name}-${timestamp}.log"

  echo "$log_file"
}

# Print script header
print_header() {
  local title="$1"
  local width=80

  echo "================================================================================"
  printf " %-78s \n" "$title"
  echo "================================================================================"
  echo "Started: $(date)"
  echo "Account: $ACCOUNT_ID"
  echo "Base Domain: $BASE_DOMAIN"
  echo "Primary Region: $AWS_PRIMARY_REGION"
  echo "================================================================================"
  echo ""
}

# Print script footer
print_footer() {
  echo ""
  echo "================================================================================"
  echo "Completed: $(date)"
  echo "================================================================================"
}

# Initialize script with standard setup
init_script() {
  load_config
  check_requirements kubectl aws jq
  verify_kubeconfig
  load_aws_credentials
}

# Export all functions
export -f log_info log_success log_warning log_error log_debug
export -f load_config load_aws_credentials check_requirements verify_kubeconfig
export -f calculate_age_days format_timestamp confirm_action create_log_file
export -f print_header print_footer init_script
