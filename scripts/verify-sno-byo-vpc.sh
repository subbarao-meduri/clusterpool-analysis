#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════
# SNO BYO-VPC Verification Script
# ═══════════════════════════════════════════════════════════════════════
# Purpose: Verify that SNO clusters are correctly using BYO VPC
# Usage: ./verify-sno-byo-vpc.sh <cluster-name> <cluster-namespace>
# ═══════════════════════════════════════════════════════════════════════

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Check arguments
if [ $# -lt 2 ]; then
    echo "Usage: $0 <cluster-name> <cluster-namespace>"
    echo ""
    echo "Example:"
    echo "  $0 sno-4xlarge-419-xxxxx sno-4xlarge-419-xxxxx"
    exit 1
fi

CLUSTER_NAME=$1
CLUSTER_NAMESPACE=$2

echo -e "${BLUE}╔════════════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║         SNO BYO-VPC VERIFICATION FOR: ${CLUSTER_NAME}${NC}"
echo -e "${BLUE}╚════════════════════════════════════════════════════════════════════════╝${NC}"
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Get Cluster Information
# ═══════════════════════════════════════════════════════════════════════

echo -e "${YELLOW}[1/6] Getting cluster information...${NC}"

# Get cluster details
if ! INFRA_ID=$(kubectl get clusterdeployment "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
    -o jsonpath='{.status.infraID}' 2>/dev/null); then
    echo -e "${RED}❌ ERROR: Could not find cluster $CLUSTER_NAME in namespace $CLUSTER_NAMESPACE${NC}"
    exit 1
fi

REGION=$(kubectl get clusterdeployment "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
    -o jsonpath='{.spec.platform.aws.region}' 2>/dev/null || echo "us-east-1")

POOL_NAME=$(kubectl get clusterdeployment "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
    -o jsonpath='{.metadata.labels.hive\.openshift\.io/cluster-pool-name}' 2>/dev/null || echo "N/A")

INSTALLED=$(kubectl get clusterdeployment "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
    -o jsonpath='{.spec.installed}' 2>/dev/null)

echo -e "  Cluster Name: ${GREEN}$CLUSTER_NAME${NC}"
echo -e "  Infra ID:     ${GREEN}$INFRA_ID${NC}"
echo -e "  Region:       ${GREEN}$REGION${NC}"
echo -e "  Pool:         ${GREEN}$POOL_NAME${NC}"
echo -e "  Installed:    ${GREEN}$INSTALLED${NC}"
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Check Elastic IPs
# ═══════════════════════════════════════════════════════════════════════

echo -e "${YELLOW}[2/6] Checking Elastic IPs...${NC}"

EIP_COUNT=$(aws ec2 describe-addresses --region "$REGION" \
    --filters "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
    --query 'length(Addresses)' --output text 2>/dev/null || echo "0")

if [ "$EIP_COUNT" -eq 0 ]; then
    echo -e "  ${GREEN}✅ PASS: Cluster has 0 EIPs (using shared VPC EIP)${NC}"
    EIP_PASS=true
else
    echo -e "  ${RED}❌ FAIL: Cluster has $EIP_COUNT EIPs (expected 0)${NC}"
    echo ""
    echo "  EIPs owned by this cluster:"
    aws ec2 describe-addresses --region "$REGION" \
        --filters "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
        --query 'Addresses[*].[PublicIp,AllocationId,Tags[?Key==`Name`].Value|[0]]' \
        --output table
    EIP_PASS=false
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Check NAT Gateways
# ═══════════════════════════════════════════════════════════════════════

echo -e "${YELLOW}[3/6] Checking NAT Gateways...${NC}"

NAT_COUNT=$(aws ec2 describe-nat-gateways --region "$REGION" \
    --filter "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
    --query 'length(NatGateways[?State!=`deleted`])' --output text 2>/dev/null || echo "0")

if [ "$NAT_COUNT" -eq 0 ]; then
    echo -e "  ${GREEN}✅ PASS: Cluster has 0 NAT Gateways (using shared VPC NAT)${NC}"
    NAT_PASS=true
else
    echo -e "  ${RED}❌ FAIL: Cluster has $NAT_COUNT NAT Gateways (expected 0)${NC}"
    echo ""
    echo "  NAT Gateways owned by this cluster:"
    aws ec2 describe-nat-gateways --region "$REGION" \
        --filter "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
        --query 'NatGateways[?State!=`deleted`].[NatGatewayId,SubnetId,State]' \
        --output table
    NAT_PASS=false
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Check Subnets
# ═══════════════════════════════════════════════════════════════════════

echo -e "${YELLOW}[4/6] Checking Subnet Usage...${NC}"

# Get subnets used by cluster
PRIVATE_SUBNETS=$(kubectl get clusterdeployment "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
    -o jsonpath='{.status.platform.aws.privateSubnets[*]}' 2>/dev/null | tr ',' '\n')

PUBLIC_SUBNETS=$(kubectl get clusterdeployment "$CLUSTER_NAME" -n "$CLUSTER_NAMESPACE" \
    -o jsonpath='{.status.platform.aws.publicSubnets[*]}' 2>/dev/null | tr ',' '\n')

PRIVATE_SUBNET_COUNT=$(echo "$PRIVATE_SUBNETS" | wc -w)
PUBLIC_SUBNET_COUNT=$(echo "$PUBLIC_SUBNETS" | wc -w)

echo -e "  Private Subnets: ${GREEN}$PRIVATE_SUBNET_COUNT${NC}"
echo "$PRIVATE_SUBNETS" | while read -r subnet; do
    [ -n "$subnet" ] && echo "    - $subnet"
done

echo -e "  Public Subnets:  ${GREEN}$PUBLIC_SUBNET_COUNT${NC}"
echo "$PUBLIC_SUBNETS" | while read -r subnet; do
    [ -n "$subnet" ] && echo "    - $subnet"
done

# Check if using shared VPC (should have 1 private + 1 public = 2 total)
TOTAL_SUBNETS=$((PRIVATE_SUBNET_COUNT + PUBLIC_SUBNET_COUNT))

if [ "$TOTAL_SUBNETS" -eq 2 ]; then
    echo -e "  ${GREEN}✅ PASS: Using 2 subnets (BYO VPC pattern)${NC}"
    SUBNET_PASS=true
elif [ "$TOTAL_SUBNETS" -ge 10 ]; then
    echo -e "  ${RED}❌ FAIL: Using $TOTAL_SUBNETS subnets (multi-AZ pattern, not BYO VPC)${NC}"
    SUBNET_PASS=false
else
    echo -e "  ${YELLOW}⚠️  WARNING: Using $TOTAL_SUBNETS subnets (unexpected count)${NC}"
    SUBNET_PASS=false
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Check VPC Ownership
# ═══════════════════════════════════════════════════════════════════════

echo -e "${YELLOW}[5/6] Checking VPC Ownership...${NC}"

# Get VPC ID
if [ -n "$PRIVATE_SUBNETS" ]; then
    FIRST_SUBNET=$(echo "$PRIVATE_SUBNETS" | head -1 | xargs)
    VPC_ID=$(aws ec2 describe-subnets --region "$REGION" \
        --subnet-ids "$FIRST_SUBNET" \
        --query 'Subnets[0].VpcId' --output text 2>/dev/null || echo "unknown")
    
    if [ "$VPC_ID" != "unknown" ]; then
        echo -e "  VPC ID: ${GREEN}$VPC_ID${NC}"
        
        # Check if VPC is owned by cluster
        VPC_CLUSTER_TAG=$(aws ec2 describe-vpcs --region "$REGION" \
            --vpc-ids "$VPC_ID" \
            --query "Vpcs[0].Tags[?Key=='kubernetes.io/cluster/${INFRA_ID}'].Value | [0]" \
            --output text 2>/dev/null || echo "None")
        
        if [ "$VPC_CLUSTER_TAG" = "owned" ]; then
            echo -e "  ${RED}❌ FAIL: VPC is owned by cluster (not shared)${NC}"
            VPC_PASS=false
        else
            echo -e "  ${GREEN}✅ PASS: VPC is not owned by cluster (shared/BYO VPC)${NC}"
            VPC_PASS=true
        fi
    else
        echo -e "  ${YELLOW}⚠️  WARNING: Could not determine VPC ID${NC}"
        VPC_PASS=false
    fi
else
    echo -e "  ${YELLOW}⚠️  WARNING: No subnets found${NC}"
    VPC_PASS=false
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Check Availability Zones
# ═══════════════════════════════════════════════════════════════════════

echo -e "${YELLOW}[6/6] Checking Availability Zones...${NC}"

# Get AZs from subnets
AZS=$(aws ec2 describe-subnets --region "$REGION" \
    --subnet-ids $PRIVATE_SUBNETS $PUBLIC_SUBNETS \
    --query 'Subnets[*].AvailabilityZone' --output text 2>/dev/null | tr '\t' '\n' | sort -u)

AZ_COUNT=$(echo "$AZS" | wc -w)

echo -e "  Availability Zones: ${GREEN}$AZ_COUNT${NC}"
echo "$AZS" | while read -r az; do
    [ -n "$az" ] && echo "    - $az"
done

if [ "$AZ_COUNT" -eq 1 ]; then
    echo -e "  ${GREEN}✅ PASS: Single AZ (BYO VPC pattern)${NC}"
    AZ_PASS=true
else
    echo -e "  ${RED}❌ FAIL: Multiple AZs (multi-AZ pattern, not BYO VPC)${NC}"
    AZ_PASS=false
fi
echo ""

# ═══════════════════════════════════════════════════════════════════════
# Summary
# ═══════════════════════════════════════════════════════════════════════

echo -e "${BLUE}╔════════════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║                              SUMMARY                                   ║${NC}"
echo -e "${BLUE}╚════════════════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Determine overall result
ALL_PASS=true
[ "$EIP_PASS" = false ] && ALL_PASS=false
[ "$NAT_PASS" = false ] && ALL_PASS=false
[ "$SUBNET_PASS" = false ] && ALL_PASS=false
[ "$VPC_PASS" = false ] && ALL_PASS=false
[ "$AZ_PASS" = false ] && ALL_PASS=false

echo "Test Results:"
[ "$EIP_PASS" = true ] && echo -e "  ${GREEN}✅ Elastic IPs${NC}" || echo -e "  ${RED}❌ Elastic IPs${NC}"
[ "$NAT_PASS" = true ] && echo -e "  ${GREEN}✅ NAT Gateways${NC}" || echo -e "  ${RED}❌ NAT Gateways${NC}"
[ "$SUBNET_PASS" = true ] && echo -e "  ${GREEN}✅ Subnets${NC}" || echo -e "  ${RED}❌ Subnets${NC}"
[ "$VPC_PASS" = true ] && echo -e "  ${GREEN}✅ VPC Ownership${NC}" || echo -e "  ${RED}❌ VPC Ownership${NC}"
[ "$AZ_PASS" = true ] && echo -e "  ${GREEN}✅ Availability Zones${NC}" || echo -e "  ${RED}❌ Availability Zones${NC}"

echo ""

if [ "$ALL_PASS" = true ]; then
    echo -e "${GREEN}╔════════════════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${GREEN}║                    ✅ ALL CHECKS PASSED ✅                             ║${NC}"
    echo -e "${GREEN}║                                                                        ║${NC}"
    echo -e "${GREEN}║  This cluster is correctly configured to use BYO VPC!                 ║${NC}"
    echo -e "${GREEN}║  • 0 EIPs (using shared VPC EIP)                                      ║${NC}"
    echo -e "${GREEN}║  • 0 NAT Gateways (using shared VPC NAT)                              ║${NC}"
    echo -e "${GREEN}║  • Single AZ deployment                                               ║${NC}"
    echo -e "${GREEN}║  • 2 subnets (1 public + 1 private)                                   ║${NC}"
    echo -e "${GREEN}╚════════════════════════════════════════════════════════════════════════╝${NC}"
    exit 0
else
    echo -e "${RED}╔════════════════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${RED}║                     ❌ SOME CHECKS FAILED ❌                           ║${NC}"
    echo -e "${RED}║                                                                        ║${NC}"
    echo -e "${RED}║  This cluster is NOT using BYO VPC correctly!                         ║${NC}"
    echo -e "${RED}║  It appears to be using the old multi-AZ configuration.               ║${NC}"
    echo -e "${RED}║                                                                        ║${NC}"
    echo -e "${RED}║  Recommended actions:                                                  ║${NC}"
    echo -e "${RED}║  1. Verify ClusterPool is using correct install-config                ║${NC}"
    echo -e "${RED}║  2. Check install-config has 'subnets' field in platform.aws          ║${NC}"
    echo -e "${RED}║  3. Verify subnet IDs point to BYO VPC subnets                        ║${NC}"
    echo -e "${RED}╚════════════════════════════════════════════════════════════════════════╝${NC}"
    exit 1
fi

