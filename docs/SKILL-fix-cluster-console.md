# Skill: Fix Cluster Console Accessibility (Post-Hibernation)

## When to Use This Skill

Use this skill when a user reports that an OpenShift cluster console URL is:
- Timing out / unreachable
- Returning connection refused
- Working via API (`oc` commands) but not via browser

The cluster was most likely recently **resumed from Hive hibernation**.

---

## Background: The Failure Chain

After a Hive cluster hibernates and resumes, the kubelet must rotate its TLS
certificates. If the Certificate Signing Requests (CSRs) are not approved
promptly, a cascade of failures occurs:

```
Hibernation resume
  -> kubelet submits CSRs (client + serving)    <-- often stuck Pending
  -> kubelet port 10250 returns TLS errors
  -> router pod stuck in ContainerCreating
     (secrets not registered in kubelet cache)
  -> Classic ELB health check HTTP:<port>/healthz fails
  -> ELB marks instance OutOfService
  -> *.apps.<cluster>.<base-domain> → TIMEOUT
```

The API (`oc` commands via port 6443) continues to work because it goes
through a separate NLB whose target health check passes.

---

## Quick Diagnosis

```bash
# 1. Identify the ClusterDeployment name from the ClusterClaim.
#    Set KUBECONFIG to your management cluster kubeconfig.
export KUBECONFIG=<path-to-management-kubeconfig>

#    Find the ClusterClaim and the cluster namespace it maps to.
#    The ClusterClaims namespace is typically the pool's management namespace.
CLAIMS_NS=<claims-namespace>        # e.g. acm-observability-usa
oc get clusterclaim.hive -n "$CLAIMS_NS" | grep <claim-name>
# The CLUSTER column shows the ClusterDeployment name (= its namespace)

# 2. Get the cluster's own kubeconfig
CLUSTER=<cluster-name>              # e.g. sno-4xlarge-421-5gxzs
oc get secret -n "$CLUSTER" \
  "$(oc get clusterdeployment.hive "$CLUSTER" -n "$CLUSTER" \
    -o jsonpath='{.spec.clusterMetadata.adminKubeconfigSecretRef.name}')" \
  -o jsonpath='{.data.kubeconfig}' | base64 -d > /tmp/cluster.kubeconfig

# 3. Check for pending CSRs
KUBECONFIG=/tmp/cluster.kubeconfig oc get csr | grep Pending

# 4. Check router pod
KUBECONFIG=/tmp/cluster.kubeconfig oc get pods -n openshift-ingress
```

If step 3 shows pending CSRs, or step 4 shows the router not Running,
proceed to the fix below.

---

## Automated Fix (Recommended)

Use the provided script from the `scripts/` directory:

```bash
# Set to the root of this repository
cd <path-to-clusterpool-analysis>

# Point at your management cluster kubeconfig
export KUBECONFIG=<path-to-management-kubeconfig>

# Diagnose only (no changes):
./scripts/fix-cluster-console.sh --cluster <cluster-name> --dry-run

# Diagnose and fix:
./scripts/fix-cluster-console.sh --cluster <cluster-name>

# If the management kubeconfig is at a non-standard location:
./scripts/fix-cluster-console.sh --cluster <cluster-name> \
  --kubeconfig <path-to-management-kubeconfig>
```

The script performs all steps below automatically.

---

## Manual Fix (Step-by-Step)

Set a shell variable for the cluster kubeconfig once and reuse it throughout:

```bash
CKC=/tmp/cluster.kubeconfig    # cluster kubeconfig (from Quick Diagnosis step 2)
CLUSTER=<cluster-name>
REGION=<aws-region>            # auto-detectable: see step 4
```

### Step 1 — Approve all pending CSRs

```bash
KUBECONFIG="$CKC" oc get csr | grep Pending

# Approve all Pending CSRs in one shot
KUBECONFIG="$CKC" oc get csr --no-headers \
  | awk '$NF=="Pending" {print $1}' \
  | xargs KUBECONFIG="$CKC" oc adm certificate approve
```

### Step 2 — Wait, then approve serving CSRs

After approving client CSRs, the kubelet reconnects and immediately submits
**serving CSRs** (different signer: `kubernetes.io/kubelet-serving`).

```bash
sleep 15

KUBECONFIG="$CKC" oc get csr | grep Pending
# Approve any new ones
KUBECONFIG="$CKC" oc get csr --no-headers \
  | awk '$NF=="Pending" {print $1}' \
  | xargs KUBECONFIG="$CKC" oc adm certificate approve
```

### Step 3 — Restart the router pod if stuck

If the router pod is in `ContainerCreating` or `CrashLoopBackOff`:

```bash
KUBECONFIG="$CKC" oc delete pod \
  -n openshift-ingress \
  "$(KUBECONFIG="$CKC" oc get pods -n openshift-ingress \
      -l app=router -o name | head -1)" \
  --grace-period=0

# Wait for it to come up
KUBECONFIG="$CKC" oc get pods -n openshift-ingress -w
```

### Step 4 — Verify ELB is InService

```bash
# Get AWS credentials and region from the ClusterDeployment
export KUBECONFIG=<path-to-management-kubeconfig>

CRED_SECRET=$(oc get clusterdeployment.hive "$CLUSTER" -n "$CLUSTER" \
  -o jsonpath='{.spec.platform.aws.credentialsSecretRef.name}')
REGION=$(oc get clusterdeployment.hive "$CLUSTER" -n "$CLUSTER" \
  -o jsonpath='{.spec.platform.aws.region}')
INFRA_ID=$(oc get clusterdeployment.hive "$CLUSTER" -n "$CLUSTER" \
  -o jsonpath='{.spec.clusterMetadata.infraID}')

export AWS_ACCESS_KEY_ID=$(oc get secret "$CRED_SECRET" -n "$CLUSTER" \
  -o jsonpath='{.data.aws_access_key_id}' | base64 -d | tr -d '\n')
export AWS_SECRET_ACCESS_KEY=$(oc get secret "$CRED_SECRET" -n "$CLUSTER" \
  -o jsonpath='{.data.aws_secret_access_key}' | base64 -d | tr -d '\n')
unset AWS_SESSION_TOKEN

# Find the running instance and the Classic ELB attached to it
INSTANCE_ID=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:kubernetes.io/cluster/${INFRA_ID},Values=owned" \
            "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)

ELB_NAME=$(aws elb describe-load-balancers --region "$REGION" --output json | \
  jq -r --arg iid "$INSTANCE_ID" \
    '.LoadBalancerDescriptions[] | select(.Instances[].InstanceId==$iid) | .LoadBalancerName' \
  | head -1)

aws elb describe-instance-health --region "$REGION" \
  --load-balancer-name "$ELB_NAME" | jq '.InstanceStates'
```

Expected output: `"State": "InService"`

### Step 5 — Verify console is accessible

```bash
CONSOLE_URL=$(oc get clusterdeployment.hive "$CLUSTER" -n "$CLUSTER" \
  -o jsonpath='{.status.webConsoleURL}')

curl -sk -o /dev/null -w "%{http_code}" "$CONSOLE_URL"
# Expected: 200
```

---

## Why Machine-Approver Doesn't Auto-Approve

The `machine-approver` controller auto-approves CSRs, but after hibernation:

1. The machine-approver itself may be slow to reconnect to the kubelet.
2. There can be a race condition where CSRs arrive faster than the approver
   processes them.
3. The approver validates that the requesting node identity matches a known
   Machine object — if Machine state is stale post-resume, approval is deferred.

Manual approval is always safe for CSRs where:
- Signer is `kubernetes.io/kube-apiserver-client-kubelet`
- Requestor is `system:serviceaccount:openshift-machine-config-operator:node-bootstrapper`
- Subject CN matches a known node name

---

## Key Resources to Check

| Resource | What to look for |
|----------|-----------------|
| `oc get csr` | Any `Pending` CSRs |
| `oc get pods -n openshift-ingress` | Router pod `Running` |
| `oc get co ingress` | `AVAILABLE=True`, `DEGRADED=False` |
| AWS ELB instance health | `InService` |
| AWS EC2 instance | `running` state |

---

## Related Scripts

| Script | Purpose |
|--------|---------|
| `scripts/fix-cluster-console.sh` | This scenario — post-hibernation console fix |
| `scripts/sync-credentials-and-cleanup.sh` | Fix DeprovisionFailed due to expired AWS credentials |
| `scripts/check-orphaned-resources.sh` | Find leaked AWS resources from failed deprovisions |
| `scripts/daily-vpc-health-check.sh` | Daily EIP quota, orphan, and pool health check |

---

## Prevention

Consider configuring the Hive `machine-approver` with a shorter reconcile
period, or add a post-resume hook that auto-approves pending CSRs.

Alternatively, after manually resuming a hibernated cluster, proactively run:

```bash
export KUBECONFIG=<path-to-management-kubeconfig>
./scripts/fix-cluster-console.sh --cluster <cluster-name> --dry-run
```

within 2-3 minutes of resume to catch CSRs before they pile up.
