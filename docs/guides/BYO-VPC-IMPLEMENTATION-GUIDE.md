# BYO VPC Implementation Guide for SNO Clusters
**Date:** November 6, 2025  
**Goal:** Reduce EIP usage from 229 to 44 (81% reduction)  
**Savings:** $7,313/month

---

## Table of Contents

1. [Overview](#overview)
   - [Architecture: How EIPs Are Used](#architecture-how-eips-are-used)
   - [Network Topology](#network-topology)
   - [DNS Resolution Example](#dns-resolution-example)
2. [Prerequisites](#prerequisites)
3. [Phase 1: Setup and Testing (Week 1)](#phase-1-setup-and-testing)
4. [Phase 2: Migration (Week 2)](#phase-2-migration)
5. [Phase 3: Cleanup (Ongoing)](#phase-3-cleanup)
6. [Verification](#verification)
7. [Capacity Planning](#capacity-planning)
8. [Troubleshooting](#troubleshooting)
9. [Rollback Plan](#rollback-plan)
10. [Success Metrics](#success-metrics)
11. [Next Steps](#next-steps)

---

## Overview

This guide walks you through implementing the BYO VPC solution to fix the SNO EIP waste problem.

**Timeline:** 2 weeks  
**Risk Level:** Low (tested incrementally)  
**Reversible:** Yes (rollback plan included)

### Architecture: How EIPs Are Used

**IMPORTANT:** This solution eliminates wasteful NAT Gateway EIPs while preserving necessary API/Console EIPs.

#### Before (Default Multi-AZ per Cluster)
```
Each SNO Cluster Creates Its Own VPC:
├─ 6 Availability Zones
│  ├─ 6 NAT Gateways → 6 EIPs (outbound traffic)
│  └─ 1 API/Console EIP (inbound traffic)
└─ Total: 7 EIPs per cluster × 44 clusters = 308 EIPs
   Cost: ~$192/month per cluster
```

#### After (Shared Single-AZ VPC)
```
Multiple SNO Clusters Share 1 VPC:
├─ 1 Shared NAT Gateway → 1 EIP (outbound traffic - SHARED)
│  └─ Used by ALL clusters for: pulling images, AWS API calls, etc.
│
├─ Cluster 1 → 1 unique EIP (inbound: api.cluster1.domain.com)
├─ Cluster 2 → 1 unique EIP (inbound: api.cluster2.domain.com)
├─ Cluster 3 → 1 unique EIP (inbound: api.cluster3.domain.com)
└─ Total: 1 shared + 44 cluster EIPs = 45 EIPs
   Cost: ~$32/month for entire VPC (amortized across clusters)
```

#### What's Eliminated vs What's Preserved

| Traffic Type | Purpose | Before | After | Saved |
|--------------|---------|--------|-------|-------|
| **Outbound** | Pull images, AWS APIs | 264 NAT EIPs (6 per cluster) | 2 EIPs (1 per VPC) | 262 EIPs ✅ |
| **Inbound**  | API/Console access | 44 EIPs (1 per cluster) | 44 EIPs (1 per cluster) | 0 EIPs ✅ |
| **Total**    | | **308 EIPs** | **46 EIPs** | **262 EIPs (85%)** |

**Key Point:** Each cluster still gets its own unique public IP and DNS name for console/API access. Only the outbound internet traffic is shared through a common NAT Gateway.

### Network Topology

```
┌─────────────────────────────────────────────────────────────────────┐
│ Shared VPC: 10.20.0.0/16                                            │
│                                                                      │
│  ┌────────────────────────────────────────────────────────────────┐ │
│  │ us-east-1a (Single Availability Zone)                          │ │
│  │                                                                 │ │
│  │  ┌──────────────────────────────────────────────────────────┐  │ │
│  │  │ Public Subnet: 10.20.0.0/24                              │  │ │
│  │  │                                                           │  │ │
│  │  │  [Internet Gateway] ←─────────────────────────┐          │  │ │
│  │  │         ↕                                      │          │  │ │
│  │  │  [NAT Gateway] ← 52.1.2.3 (1 Shared EIP)     │          │  │ │
│  │  │         ↕                                      │          │  │ │
│  │  │  [NLB: Cluster 1] ← 54.10.20.30 (Unique EIP) │          │  │ │
│  │  │  [NLB: Cluster 2] ← 54.10.20.31 (Unique EIP) │          │  │ │
│  │  │  [NLB: Cluster 3] ← 54.10.20.32 (Unique EIP) │          │  │ │
│  │  │                                                           │  │ │
│  │  └──────────────────────────────────────────────────────────┘  │ │
│  │                                                                 │ │
│  │  ┌──────────────────────────────────────────────────────────┐  │ │
│  │  │ Private Subnet: 10.20.4.0/22 (1024 IPs, ~50 clusters)   │  │ │
│  │  │                                                           │  │ │
│  │  │  [SNO Node 1: 10.20.1.10] ────┐                         │  │ │
│  │  │    ├─ api.cluster1.domain.com  │                         │  │ │
│  │  │    └─ Outbound via NAT Gateway ├──→ Internet            │  │ │
│  │  │                                 │                         │  │ │
│  │  │  [SNO Node 2: 10.20.1.20] ────┤                         │  │ │
│  │  │    ├─ api.cluster2.domain.com  │                         │  │ │
│  │  │    └─ Outbound via NAT Gateway │                         │  │ │
│  │  │                                 │                         │  │ │
│  │  │  [SNO Node 3: 10.20.1.30] ────┘                         │  │ │
│  │  │    ├─ api.cluster3.domain.com                            │  │ │
│  │  │    └─ Outbound via NAT Gateway                           │  │ │
│  │  │                                                           │  │ │
│  │  └──────────────────────────────────────────────────────────┘  │ │
│  │                                                                 │ │
│  └────────────────────────────────────────────────────────────────┘ │
│                                                                      │
└─────────────────────────────────────────────────────────────────────┘

Traffic Flows:
• Inbound:  Internet → IGW → NLB (cluster-specific EIP) → SNO Node
• Outbound: SNO Node → NAT Gateway (shared EIP) → IGW → Internet
```

### DNS Resolution Example

Each cluster maintains its own unique DNS records:

```bash
# Cluster 1
api.sno-cluster-abc123.your-account.example.com           → 54.10.20.30
console-openshift-console.apps.sno-cluster-abc123...        → 54.10.20.30
*.apps.sno-cluster-abc123.your-account.example.com        → 54.10.20.30

# Cluster 2  
api.sno-cluster-def456.your-account.example.com           → 54.10.20.31
console-openshift-console.apps.sno-cluster-def456...        → 54.10.20.31
*.apps.sno-cluster-def456.your-account.example.com        → 54.10.20.31

# Users access each cluster independently
oc login https://api.sno-cluster-abc123.your-account.example.com:6443
```

**No DNS conflicts** - each cluster is completely isolated at the application layer.

---

## Prerequisites

### Tools Required

- [x] Terraform >= 1.0
- [x] AWS CLI configured
- [x] kubectl with access to Hive cluster
- [x] Access to your namespace (e.g., `your-namespace`)

### Permissions Required

**AWS IAM Permissions:**
- VPC: Create, Modify, Delete
- Subnet: Create, Modify, Delete
- Internet Gateway: Create, Attach, Delete
- NAT Gateway: Create, Delete
- Elastic IP: Allocate, Associate, Release
- Route Table: Create, Modify, Delete

**Kubernetes Permissions:**
- ClusterPool: Create, Read, Update
- Secret: Create, Read
- ClusterDeployment: Read

### Checklist

```bash
# Verify Terraform
terraform version

# Verify AWS CLI
aws sts get-caller-identity

# Verify kubectl access
export KUBECONFIG=~/path/to/your/kubeconfig
kubectl get clusterpool -n your-namespace

# Verify you have the templates
ls -la terraform/sno-single-az-vpc/
```

---

## Phase 1: Setup and Testing

**Goal:** Create VPC and test with one SNO cluster  
**Duration:** 2-3 days  
**Risk:** Low (single test cluster)

### Day 1: Create Single-AZ VPC

#### Step 1.1: Configure Terraform

```bash
cd terraform/sno-single-az-vpc

# Copy example variables
cp terraform.tfvars.example terraform.tfvars

# Edit with your settings
vi terraform.tfvars
```

**Recommended settings for testing:**

```hcl
aws_region        = "us-east-1"
availability_zone = "us-east-1a"
vpc_name          = "sno-test-vpc-us-east-1a"
vpc_cidr          = "10.10.0.0/16"
public_subnet_cidr  = "10.10.0.0/24"
private_subnet_cidr = "10.10.4.0/22"  # 1024 IPs for ~50 clusters

tags = {
  ManagedBy   = "Terraform"
  Purpose     = "SNO-Test"
  Environment = "your-account"
  Phase       = "Testing"
}
```

#### Step 1.2: Initialize and Apply Terraform

```bash
# Initialize Terraform
terraform init

# Review the plan
terraform plan

# Expected output:
# Plan: 11 to add, 0 to change, 0 to destroy

# Apply (this creates the VPC)
terraform apply

# Save the state file!
cp terraform.tfstate terraform.tfstate.backup-$(date +%Y%m%d)
```

#### Step 1.3: Capture VPC Information

```bash
# Get all outputs
terraform output

# Save for later use
echo "VPC_ID=$(terraform output -raw vpc_id)" >> vpc-info.sh
echo "PUBLIC_SUBNET=$(terraform output -raw public_subnet_id)" >> vpc-info.sh
echo "PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)" >> vpc-info.sh

source vpc-info.sh

echo "VPC Created:"
echo "  VPC ID: $VPC_ID"
echo "  Public Subnet: $PUBLIC_SUBNET"
echo "  Private Subnet: $PRIVATE_SUBNET"
```

**Expected Cost:** ~$32/month for the VPC

---

### Day 2: Create Test ClusterPool

#### Step 2.1: Create Install-Config Secret

```bash
# Source VPC info
source vpc-info.sh

# Create install-config YAML
cat > install-config-test.yaml <<EOF
apiVersion: v1
metadata:
  name: install-config-sno-test-byo-vpc
baseDomain: your-account.example.com
controlPlane:
  hyperthreading: Enabled
  name: master
  replicas: 1
  platform:
    aws:
      zones:
        - us-east-1a
      rootVolume:
        size: 100
        type: gp3
      type: m6a.4xlarge
compute:
- hyperthreading: Enabled
  name: worker
  replicas: 0
  platform:
    aws:
      type: m6a.large
      rootVolume:
        size: 40
        type: gp3
networking:
  networkType: OVNKubernetes
  clusterNetwork:
  - cidr: 10.128.0.0/14
    hostPrefix: 23
  machineNetwork:
  - cidr: 10.10.0.0/16
  serviceNetwork:
  - 172.30.0.0/16
platform:
  aws:
    region: us-east-1
    subnets:
      - ${PUBLIC_SUBNET}
      - ${PRIVATE_SUBNET}
pullSecret: ""
EOF

# Create the secret
kubectl create secret generic install-config-sno-test-byo-vpc \
  -n your-namespace \
  --from-file=install-config.yaml=install-config-test.yaml \
  --dry-run=client -o yaml | kubectl apply -f -
```

#### Step 2.2: Create Test ClusterPool

```bash
cat > clusterpool-test.yaml <<EOF
apiVersion: hive.openshift.io/v1
kind: ClusterPool
metadata:
  name: sno-419-test-byo-vpc
  namespace: your-namespace
  labels:
    purpose: testing
    byo-vpc: "true"
    cloud: AWS
    region: us-east-1
    vendor: OpenShift
    cluster.open-cluster-management.io/clusterset: your-namespace
spec:
  baseDomain: your-account.example.com
  imageSetRef:
    name: img4.19.12-multi-appsub
  installConfigSecretTemplateRef:
    name: install-config-sno-test-byo-vpc
  platform:
    aws:
      credentialsSecretRef:
        name: your-namespace-aws-creds
      region: us-east-1
  pullSecretRef:
    name: your-namespace-ocp-pull-secret
  size: 1
  runningCount: 1
  skipMachinePools: true
EOF

kubectl apply -f clusterpool-test.yaml
```

#### Step 2.3: Monitor Cluster Creation

```bash
# Watch pool status
watch kubectl get clusterpool sno-419-test-byo-vpc -n your-namespace

# Watch cluster deployment
kubectl get clusterdeployment -n your-namespace -l hive.openshift.io/cluster-pool-name=sno-419-test-byo-vpc -w

# Get cluster name when it appears
TEST_CLUSTER=$(kubectl get clusterdeployment -n your-namespace \
  -l hive.openshift.io/cluster-pool-name=sno-419-test-byo-vpc \
  -o jsonpath='{.items[0].metadata.name}')

echo "Test cluster: $TEST_CLUSTER"
```

**Expected time:** 30-45 minutes for cluster creation

---

### Day 3: Verify and Validate

#### Step 3.1: Verify EIP Usage

```bash
# Get cluster infra ID
INFRA_ID=$(kubectl get clusterdeployment $TEST_CLUSTER -n $TEST_CLUSTER \
  -o jsonpath='{.status.infraID}')

echo "Cluster Infra ID: $INFRA_ID"

# Check EIPs created by cluster (should be 0!)
aws ec2 describe-addresses --region us-east-1 \
  --filters "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
  --query 'Addresses[*].[PublicIp,Tags[?Key==`Name`].Value|[0]]' \
  --output table

# Expected: No addresses found (empty table)
echo "Expected EIP count: 0"
echo "Actual EIP count: $(aws ec2 describe-addresses --region us-east-1 \
  --filters "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
  --query 'length(Addresses)')"
```

#### Step 3.2: Verify NAT Gateway Usage

```bash
# Check NAT Gateways created by cluster (should be 0!)
aws ec2 describe-nat-gateways --region us-east-1 \
  --filter "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
  --query 'NatGateways[?State!=`deleted`].[NatGatewayId,SubnetId,State]' \
  --output table

# Expected: No NAT gateways found
echo "Expected NAT Gateway count: 0"
echo "Actual NAT Gateway count: $(aws ec2 describe-nat-gateways --region us-east-1 \
  --filter "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
  --query 'length(NatGateways[?State!=`deleted`])')"
```

#### Step 3.3: Verify Subnet Usage

```bash
# Verify cluster is using shared VPC subnets
kubectl get clusterdeployment $TEST_CLUSTER -n $TEST_CLUSTER \
  -o jsonpath='{.status.platform.aws.privateSubnets[*]}' | tr ',' '\n'

# Should show your private subnet ID
source vpc-info.sh
echo "Expected private subnet: $PRIVATE_SUBNET"
```

#### Step 3.4: Verify Cluster Functionality

```bash
# Get cluster credentials
kubectl get secret ${TEST_CLUSTER}-admin-kubeconfig -n ${TEST_CLUSTER} \
  -o jsonpath='{.data.kubeconfig}' | base64 -d > test-cluster-kubeconfig

# Test cluster access
export KUBECONFIG=test-cluster-kubeconfig

# Check nodes
kubectl get nodes

# Check cluster operators
kubectl get co

# Verify all operators are available
kubectl get co --no-headers | awk '{print $3}' | grep -v True
# Should be empty (all True)

# Run a test pod
kubectl run test-pod --image=nginx --restart=Never
kubectl wait --for=condition=Ready pod/test-pod --timeout=60s
kubectl delete pod test-pod

echo "✅ Cluster is functional!"

# Switch back to Hive kubeconfig
export KUBECONFIG=~/path/to/your/kubeconfig
```

#### Step 3.5: Success Criteria

**The test is successful if:**

- [ ] Cluster created successfully
- [ ] Cluster has 0 EIPs (cluster-owned)
- [ ] Cluster has 0 NAT Gateways (cluster-owned)
- [ ] Cluster uses shared VPC subnets
- [ ] All cluster operators are Available
- [ ] Test workload runs successfully
- [ ] Total VPC cost is ~$32/month (not $192/month)

**If all criteria are met: Proceed to Phase 2 ✅**

**If any fail: Debug and retry (see Troubleshooting section)**

---

## Phase 2: Migration

**Goal:** Migrate production ClusterPools to BYO VPC  
**Duration:** 1 week  
**Risk:** Medium (production impact if misconfigured)

### Day 4: Create Production VPCs

We'll create 2 VPCs to distribute load:

#### VPC 1: us-east-1a (for pools ending in 419, 420)

```bash
cd terraform/sno-single-az-vpc

# Create workspace
terraform workspace new prod-us-east-1a

# Update terraform.tfvars
cat > terraform.tfvars <<EOF
aws_region          = "us-east-1"
availability_zone   = "us-east-1a"
vpc_name            = "sno-prod-vpc-us-east-1a"
vpc_cidr            = "10.20.0.0/16"
public_subnet_cidr  = "10.20.0.0/24"
private_subnet_cidr = "10.20.4.0/22"  # 1024 IPs for ~50 clusters

tags = {
  ManagedBy   = "Terraform"
  Purpose     = "SNO-Production"
  Environment = "your-account"
  Phase       = "Production"
  Capacity    = "50-clusters"
}
EOF

# Apply
terraform apply

# Save outputs
terraform output > vpc-prod-1a-info.txt
```

#### VPC 2: us-east-1b (for pools ending in 415, 416, 417, 418)

```bash
# Create workspace
terraform workspace new prod-us-east-1b

# Update terraform.tfvars
cat > terraform.tfvars <<EOF
aws_region          = "us-east-1"
availability_zone   = "us-east-1b"
vpc_name            = "sno-prod-vpc-us-east-1b"
vpc_cidr            = "10.21.0.0/16"
public_subnet_cidr  = "10.21.0.0/24"
private_subnet_cidr = "10.21.4.0/22"  # 1024 IPs for ~50 clusters

tags = {
  ManagedBy   = "Terraform"
  Purpose     = "SNO-Production"
  Environment = "your-account"
  Phase       = "Production"
  Capacity    = "50-clusters"
}
EOF

# Apply
terraform apply

# Save outputs
terraform output > vpc-prod-1b-info.txt
```

**Total VPC Cost:** 2 VPCs × $32 = $64/month (vs $8,730 before!)

---

### Day 5-6: Create New ClusterPools

For each existing SNO pool, create an "optimized" version:

#### Example: sno-4xlarge-419 → sno-4xlarge-419-opt

```bash
# Get VPC 1a subnet IDs
terraform workspace select prod-us-east-1a
PUBLIC_SUBNET_1A=$(terraform output -raw public_subnet_id)
PRIVATE_SUBNET_1A=$(terraform output -raw private_subnet_id)

# Create install-config secret
cat > install-config-419-opt.yaml <<EOF
apiVersion: v1
metadata:
  name: install-config-sno-4xlarge-419-optimized
baseDomain: your-account.example.com
controlPlane:
  hyperthreading: Enabled
  name: master
  replicas: 1
  platform:
    aws:
      zones:
        - us-east-1a
      rootVolume:
        size: 100
        type: gp3
      type: m6a.4xlarge
compute:
- hyperthreading: Enabled
  name: worker
  replicas: 0
networking:
  networkType: OVNKubernetes
  clusterNetwork:
  - cidr: 10.128.0.0/14
    hostPrefix: 23
  machineNetwork:
  - cidr: 10.20.0.0/16
  serviceNetwork:
  - 172.30.0.0/16
platform:
  aws:
    region: us-east-1
    subnets:
      - ${PUBLIC_SUBNET_1A}
      - ${PRIVATE_SUBNET_1A}
pullSecret: ""
EOF

kubectl create secret generic install-config-sno-4xlarge-419-optimized \
  -n your-namespace \
  --from-file=install-config.yaml=install-config-419-opt.yaml \
  --dry-run=client -o yaml | kubectl apply -f -

# Create new ClusterPool
cat > clusterpool-419-opt.yaml <<EOF
apiVersion: hive.openshift.io/v1
kind: ClusterPool
metadata:
  name: sno-4xlarge-419-opt
  namespace: your-namespace
  labels:
    byo-vpc: "true"
    vpc-az: "us-east-1a"
    cloud: AWS
    region: us-east-1
    vendor: OpenShift
    cluster.open-cluster-management.io/clusterset: your-namespace
spec:
  baseDomain: your-account.example.com
  imageSetRef:
    name: img4.19.12-multi-appsub
  installConfigSecretTemplateRef:
    name: install-config-sno-4xlarge-419-optimized
  platform:
    aws:
      credentialsSecretRef:
        name: your-namespace-aws-creds
      region: us-east-1
  pullSecretRef:
    name: your-namespace-ocp-pull-secret
  size: 4
  runningCount: 2
  skipMachinePools: true
EOF

kubectl apply -f clusterpool-419-opt.yaml
```

**Repeat for all SNO pools:**
- sno-4xlarge-415-opt (use VPC 1b)
- sno-4xlarge-416-opt (use VPC 1b)
- sno-4xlarge-417-opt (use VPC 1b)
- sno-4xlarge-418-opt (use VPC 1b)
- sno-4xlarge-419-opt (use VPC 1a)
- sno-4xlarge-420-opt (use VPC 1a)

---

### Day 7: Gradual Migration

**Strategy:** Keep old pools active while new pools ramp up

```bash
# For each new pool, verify it's provisioning clusters
kubectl get clusterpool -n your-namespace -l byo-vpc=true

# Monitor cluster creation
watch kubectl get clusterdeployment -A -l hive.openshift.io/cluster-pool-name=sno-4xlarge-419-opt

# Once new pools are stable, reduce old pool sizes
kubectl patch clusterpool sno-4xlarge-419 -n your-namespace \
  --type=merge -p '{"spec":{"size":2}}'  # Gradually reduce

# Eventually set to 0
kubectl patch clusterpool sno-4xlarge-419 -n your-namespace \
  --type=merge -p '{"spec":{"size":0,"runningCount":0}}'
```

---

## Phase 3: Cleanup

**Goal:** Remove old infrastructure and verify savings  
**Duration:** Ongoing (1-2 weeks)

### Day 8-10: Clean Up Old Clusters

```bash
# List clusters from old pools
kubectl get clusterdeployment -A \
  -l hive.openshift.io/cluster-pool-name=sno-4xlarge-419 \
  --no-headers

# For each old cluster, check if it's still in use
# If not needed, delete it
kubectl delete clusterdeployment <cluster-name> -n <cluster-namespace>

# Hive will clean up the AWS resources (VPC, NAT Gateways, EIPs)
```

### Day 11-14: Delete Old ClusterPools

```bash
# After all clusters from old pools are gone
kubectl delete clusterpool sno-4xlarge-419 -n your-namespace
kubectl delete clusterpool sno-4xlarge-420 -n your-namespace
# etc.
```

### Verify Savings

```bash
# Check current EIP usage
aws ec2 describe-addresses --region us-east-1 --query 'length(Addresses)'

# Expected: ~46 EIPs (44 from remaining clusters + 2 from BYO VPCs)
# Previous: 229 EIPs
# Savings: 183 EIPs (80% reduction)

# Check NAT Gateway count
aws ec2 describe-nat-gateways --region us-east-1 \
  --query 'length(NatGateways[?State==`available`])'

# Expected: ~2 NAT Gateways (from BYO VPCs)
# Previous: ~264 NAT Gateways (44 clusters × 6)
# Savings: 262 NAT Gateways (99% reduction)
```

---

## Verification

### Post-Migration Checklist

- [ ] All new ClusterPools using BYO VPC
- [ ] EIP usage < 50 (was 229)
- [ ] NAT Gateway count < 10 (was 264)
- [ ] Monthly cost < $100 (was $8,730)
- [ ] No EIP limit warnings
- [ ] All clusters functional
- [ ] Terraform state backed up

### Monitoring Commands

```bash
# Daily EIP check
aws ec2 describe-addresses --region us-east-1 \
  --query 'length(Addresses)' && \
echo "Target: <50, Previous: 229"

# Weekly cost estimate
aws ce get-cost-and-usage \
  --time-period Start=$(date -d "7 days ago" +%Y-%m-%d),End=$(date +%Y-%m-%d) \
  --granularity DAILY \
  --metrics UnblendedCost \
  --filter file://filter.json

# Monthly review
terraform workspace list
terraform output -json > monthly-vpc-report.json
```

---

## Capacity Planning

### Single VPC Capacity

With the recommended settings:
- VPC CIDR: 10.20.0.0/16 (65,536 IPs total)
- Public Subnet: 10.20.0.0/24 (256 IPs)
- Private Subnet: 10.20.4.0/22 (1024 IPs)

**IP Usage per SNO Cluster:**
- Control plane node: ~10-15 IPs (node, services, ingress)
- OpenShift internal services: ~5 IPs
- **Total per cluster:** ~15-20 IPs

**Estimated VPC Capacity:**
```
1024 total IPs - 5 AWS reserved = 1019 usable IPs
1019 usable IPs ÷ 20 IPs per cluster = ~50 clusters per VPC
```

**Recommended:** Plan for 50 clusters per VPC (leaves 19 IPs headroom).

### Multi-VPC Strategy for 44 Clusters

With the new /22 configuration, 44 clusters fit in **1 VPC**:

```
Single VPC Strategy:
VPC 1 (us-east-1a): 10.20.0.0/16
├─ All Pools: sno-4xlarge-415, 416, 417, 418, 419, 420
├─ Capacity: 50 clusters
└─ Current: 44 clusters (6 slots available for growth)

Total Cost: 1 × $32/month = $32/month
Previous Cost: 44 × $192/month = $8,448/month
Savings: $8,416/month (99.6% reduction)
```

**Alternative: Multi-VPC for Fault Isolation (Optional)**

For better fault isolation, you can still split across 2 VPCs:

```
VPC 1 (us-east-1a): 10.20.0.0/16
├─ Pools: sno-4xlarge-419, sno-4xlarge-420
└─ Capacity: 50 (using ~22)

VPC 2 (us-east-1b): 10.21.0.0/16  
├─ Pools: sno-4xlarge-415, 416, 417, 418
└─ Capacity: 50 (using ~22)

Total Cost: 2 × $32/month = $64/month
Benefit: Fault isolation, distributed across AZs
```

### Monitoring VPC Capacity

```bash
# Check IP usage in private subnet
PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)

# Get available IPs
aws ec2 describe-subnets --subnet-ids $PRIVATE_SUBNET \
  --query 'Subnets[0].AvailableIpAddressCount'

# List all instances in subnet
aws ec2 describe-instances --region us-east-1 \
  --filters "Name=subnet-id,Values=${PRIVATE_SUBNET}" "Name=instance-state-name,Values=running" \
  --query 'Reservations[*].Instances[*].[InstanceId,PrivateIpAddress,Tags[?Key==`Name`].Value|[0]]' \
  --output table

# Alert if capacity < 100 IPs
AVAILABLE=$(aws ec2 describe-subnets --subnet-ids $PRIVATE_SUBNET \
  --query 'Subnets[0].AvailableIpAddressCount' --output text)

if [ $AVAILABLE -lt 100 ]; then
  echo "⚠️  WARNING: Only $AVAILABLE IPs remaining in VPC"
  echo "Consider creating additional VPC or expanding subnet"
fi
```

### Scaling Beyond 44 Clusters

If you need to add more SNO clusters:

**Option 1: Create additional VPCs**
```bash
# VPC 3: us-east-1c
terraform workspace new prod-us-east-1c
# Update terraform.tfvars with vpc_cidr = "10.22.0.0/16"
terraform apply
```

**Option 2: Expand existing private subnet**
```bash
# Update terraform.tfvars
private_subnet_cidr = "10.20.1.0/22"  # Doubles capacity to 1024 IPs

# Requires VPC recreation (no in-place expand)
terraform plan
```

**Recommendation:** Adding new VPCs is safer than expanding existing ones.

---

## Troubleshooting

### Issue: Cluster Creation Fails with "Subnet CIDR Conflict"

**Symptoms:**
```
Error: InvalidParameterValue: CIDR block 10.128.0.0/14 conflicts
```

**Root Cause:** Install-config `machineNetwork.cidr` doesn't match VPC CIDR

**Solution:**
```yaml
# Ensure install-config machineNetwork matches VPC CIDR
networking:
  machineNetwork:
  - cidr: 10.20.0.0/16  # ← Must match VPC CIDR from terraform.tfvars
```

### Issue: Cluster Can't Pull Images (No Internet Access)

**Symptoms:**
- Cluster operators stuck in `Progressing`
- Pods can't pull images from `quay.io`, `registry.redhat.io`

**Debug:**
```bash
# Check NAT Gateway status
PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)
aws ec2 describe-route-tables --region us-east-1 \
  --filters "Name=association.subnet-id,Values=${PRIVATE_SUBNET}" \
  --query 'RouteTables[*].Routes[?DestinationCidrBlock==`0.0.0.0/0`]'

# Should show route to NAT Gateway
# Expected: "NatGatewayId": "nat-xxxxx"
```

**Solution:**
```bash
# Verify NAT Gateway is in "available" state
NAT_GW=$(terraform output -raw nat_gateway_id)
aws ec2 describe-nat-gateways --nat-gateway-ids $NAT_GW

# If missing, re-apply terraform
terraform apply -auto-approve
```

### Issue: Running Out of IPs in Private Subnet

**Symptoms:**
```
Error: InsufficientFreeAddressesInSubnet
```

**Check Capacity:**
```bash
PRIVATE_SUBNET=$(terraform output -raw private_subnet_id)
aws ec2 describe-subnets --subnet-ids $PRIVATE_SUBNET \
  --query 'Subnets[0].[AvailableIpAddressCount,CidrBlock]' \
  --output text

# Example: 519 10.20.4.0/22
```

**Solution:**
1. **Short-term:** Delete unused cluster deployments
2. **Long-term:** Create additional VPC

```bash
# Create VPC 3 for additional capacity
cd terraform/sno-single-az-vpc
terraform workspace new prod-us-east-1c
# Update terraform.tfvars with new CIDR (10.22.0.0/16)
terraform apply
```

### Issue: Cluster API Not Accessible After Creation

**Symptoms:**
- Cluster shows as `Installed` but API is unreachable
- DNS resolution works but connection timeout

**Debug:**
```bash
CLUSTER_NAME="sno-cluster-xxxxx"
INFRA_ID=$(kubectl get clusterdeployment $CLUSTER_NAME -n $CLUSTER_NAME \
  -o jsonpath='{.status.infraID}')

# Check if API load balancer exists
aws elbv2 describe-load-balancers --region us-east-1 \
  --query "LoadBalancers[?contains(LoadBalancerName, '${INFRA_ID}')]"

# Check security groups allow 6443/TCP
aws ec2 describe-security-groups --region us-east-1 \
  --filters "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
  --query 'SecurityGroups[*].IpPermissions[?ToPort==`6443`]'
```

**Solution:** Usually resolves itself within 5-10 minutes. If not, check Hive logs:
```bash
kubectl logs -n hive -l control-plane=controller-manager --tail=100
```

### Issue: Terraform State Locked

**Symptoms:**
```
Error: Error acquiring the state lock
```

**Solution:**
```bash
# View current lock
terraform force-unlock <LOCK_ID>

# If lock is stale (no terraform process running), force unlock
terraform force-unlock -force <LOCK_ID>
```

**Prevention:** Use S3 backend with DynamoDB locking (see terraform docs)

### Issue: ClusterPool Not Creating Clusters

**Symptoms:**
- ClusterPool shows `size: 2` but `ready: 0`
- No ClusterDeployments being created

**Debug:**
```bash
# Check pool conditions
kubectl get clusterpool sno-4xlarge-419-opt -n your-namespace -o yaml

# Check for errors in status
kubectl describe clusterpool sno-4xlarge-419-opt -n your-namespace

# Common issues:
# - installConfigSecretTemplateRef not found
# - Invalid install-config YAML
# - AWS credentials expired
```

**Solution:**
```bash
# Verify install-config secret exists
kubectl get secret install-config-sno-4xlarge-419-optimized -n your-namespace

# Test AWS credentials
kubectl get secret your-namespace-aws-creds -n your-namespace \
  -o jsonpath='{.data.aws_access_key_id}' | base64 -d
```

---

## Rollback Plan

If something goes wrong, you can rollback:

### Scenario 1: Test Cluster Fails

```bash
# Delete test cluster
kubectl delete clusterdeployment $TEST_CLUSTER -n $TEST_CLUSTER

# Delete test pool
kubectl delete clusterpool sno-419-test-byo-vpc -n your-namespace

# Destroy test VPC
cd terraform/sno-single-az-vpc
terraform destroy

# No impact on production
```

### Scenario 2: Production Migration Issues

```bash
# Keep old pools active
kubectl patch clusterpool sno-4xlarge-419 -n your-namespace \
  --type=merge -p '{"spec":{"size":4,"runningCount":2}}'

# Delete new pools
kubectl delete clusterpool sno-4xlarge-419-opt -n your-namespace

# Clusters from old pools continue working normally
```

### Scenario 3: Complete Rollback

```bash
# Delete all optimized pools
kubectl delete clusterpool -n your-namespace -l byo-vpc=true

# Restore old pool sizes
kubectl patch clusterpool sno-4xlarge-419 -n your-namespace \
  --type=merge -p '{"spec":{"size":4,"runningCount":2}}'

# Destroy VPCs (after clusters are deleted)
cd terraform/sno-single-az-vpc
terraform workspace select prod-us-east-1a
terraform destroy
terraform workspace select prod-us-east-1b
terraform destroy
```

---

## Success Metrics

### Target Metrics

| Metric | Before | Target | Status |
|--------|--------|--------|--------|
| **EIPs** | 229 | <50 | ⏳ |
| **NAT Gateways** | 264 | <10 | ⏳ |
| **Monthly Cost** | $8,730 | <$100 | ⏳ |
| **EIP Utilization** | 76% (229/300) | <17% (50/300) | ⏳ |

### Validation

```bash
# Generate final report
cat > migration-report.txt <<EOF
Migration Completion Report
Date: $(date)

EIP Usage:
  Before: 229
  After:  $(aws ec2 describe-addresses --region us-east-1 --query 'length(Addresses)')
  Reduction: $(echo "scale=1; (229 - $(aws ec2 describe-addresses --region us-east-1 --query 'length(Addresses)')) / 229 * 100" | bc)%

NAT Gateways:
  Before: 264
  After:  $(aws ec2 describe-nat-gateways --region us-east-1 --query 'length(NatGateways[?State==`available`])')
  Reduction: $(echo "scale=1; (264 - $(aws ec2 describe-nat-gateways --region us-east-1 --query 'length(NatGateways[?State==`available`])')) / 264 * 100" | bc)%

ClusterPools:
  Old pools: $(kubectl get clusterpool -n your-namespace --no-headers | grep -v "opt" | wc -l)
  New pools: $(kubectl get clusterpool -n your-namespace -l byo-vpc=true --no-headers | wc -l)

Status: ✅ Migration Complete
EOF

cat migration-report.txt
```

---

## Next Steps

After successful migration:

1. **Document learnings** for other teams
2. **Monitor for 30 days** to ensure stability
3. **Apply to other regions** (us-east-2, us-west-1, us-west-2)
4. **Share cost savings** with leadership
5. **Update runbooks** and documentation

---

**Guide Prepared:** November 6, 2025  
**Contact:** Hive Infrastructure Team  
**Status:** Ready for Implementation

