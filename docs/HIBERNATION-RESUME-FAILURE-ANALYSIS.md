# Hibernation Resume Failure Analysis

**Date:** 2026-04-21
**Clusters Investigated:** sno-4xlarge-421-4qs5x, sno-4xlarge-421-qnr8q
**OpenShift Version:** 4.21.0 (kubelet v1.34.2)
**Status:** Initial findings — requires further validation

---

## Executive Summary

Clusters hibernated by the `hibernation-cronjob` at 23:00 UTC fail to become
fully functional after resume. Hive reports the cluster as "Running" and
"Reachable," but the OpenShift console is inaccessible, workloads are stuck, and
ManagedCluster shows as unreachable on the hub.

The issue is caused by **kubelet certificate expiration during hibernation**,
combined with the fact that the `cluster-machine-approver` (which auto-approves
kubelet CSRs) is itself a regular pod that cannot start until the kubelet has
valid certificates. This is **documented behavior by Red Hat** — not a bug —
but the `hibernation-cronjob` does not account for it.

**Confidence Level:** See [Confidence Assessment](#confidence-assessment) below.

---

## Problem Description

### What Users See

1. User claims a cluster from the pool
2. At 23:00 UTC, the `hibernation-cronjob` sets `spec.powerState: Hibernating`
   on all ClusterDeployments without the `hibernate: skip` label
3. At 05:00 UTC (or manually), the cluster is resumed via
   `spec.powerState: Running`
4. Hive transitions the cluster to `Running` state (EC2 instance started, API
   reachable)
5. **But:** the OpenShift console, router, authentication, and all workloads are
   broken
6. The ManagedCluster on the hub shows `Available: Unknown` (klusterlet can't
   reconnect)

### Why `createmanagedcluster=false` Clusters Appear Immune

This is a **correlation, not causation**. Users who check out clusters via the
lifeguard tooling (which sets `createmanagedcluster=false`) also tend to add the
`hibernate: skip` label to their ClusterDeployments. The cronjob skips those
clusters entirely — they are never hibernated, so the CSR issue never triggers.

The annotation does not protect them. The `hibernate: skip` label does.

---

## Root Cause: Kubelet Certificate Expiration During Hibernation

### Background: OpenShift Certificate Lifecycle

OpenShift kubelet certificates follow this lifecycle:

| Phase | Certificate | Validity | Rotation |
|-------|------------|----------|----------|
| Initial bootstrap (first 24h) | Bootstrap client cert from Ignition | **24 hours** | N/A — single use |
| After first rotation (24h+) | Kubelet-managed client cert | **30 days** | Auto at ~80% (day 24) |
| Kubelet serving cert | Managed by kubelet | **30 days** | Auto at ~80% |
| Bootstrap CA | Cluster CA | 10 years | N/A |

Key constraint from Red Hat documentation:

> "You must wait at least 24 hours after cluster installation before hibernating
> your cluster to allow for the first certification rotation."
>
> — [Hibernating an OpenShift Container Platform cluster (OCP 4.18)](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/backup_and_restore/hibernating-cluster)

### Two Distinct Failure Modes Identified

#### Failure Mode 1: New Clusters Hibernated Before First Cert Rotation

**Trigger:** Cluster provisioned same day, hibernated by cronjob at 23:00 UTC
before reaching the 24-hour mark.

**What happens:**
1. Cluster is provisioned (e.g., at 12:50 UTC)
2. Kubelet is using the initial bootstrap client cert (valid 24h)
3. Cronjob hibernates the cluster at 23:00 UTC (~10 hours after install)
4. The 24-hour bootstrap cert expires while the cluster is stopped (at ~12:50
   UTC the next day)
5. On resume, kubelet cannot authenticate to the API server
6. Kubelet falls back to the `node-bootstrapper` ServiceAccount to create CSRs
7. CSRs sit in `Pending` because the `cluster-machine-approver` pod hasn't
   started yet
8. All pods remain stuck in `ContainerCreating`

**Evidence (sno-4xlarge-421-4qs5x):**
- Provisioned: 2026-04-20T12:50:01Z
- Hibernated by cronjob: 2026-04-20T23:00:00Z (~10h after install)
- Resumed: 2026-04-21T19:36:40Z
- First CSR appeared: 2026-04-21T19:37:39Z (from `node-bootstrapper`)
- CSR was Pending for **16 minutes** with no auto-approval

#### Failure Mode 2: Prolonged Hibernation Exceeding Cert Validity

**Trigger:** Cluster hibernated for more than ~25-30 days.

**What happens:**
1. Cluster has been running long enough to complete initial cert rotation
2. Kubelet has a 30-day client cert
3. Cluster is hibernated for an extended period
4. The 30-day cert expires during hibernation
5. Same CSR deadlock as Failure Mode 1

**Evidence (sno-4xlarge-421-qnr8q):**
- Provisioned: 2026-02-24T11:08:28Z
- Hibernated: ~2026-03-26 (26 days before resume)
- 30-day kubelet cert (issued ~Mar 20 at last rotation) expired ~Apr 19
- On resume: 22+ CSRs from `node-bootstrapper` in Pending state
- Recovery more complex due to deeper cert chain staleness

### Why the Machine-Approver Cannot Self-Recover

The `cluster-machine-approver` is a regular pod (not a static pod). On SNO
clusters, it runs on the same (and only) node as the kubelet. When the kubelet's
certificates have expired:

1. Kubelet cannot serve the container runtime API (serving cert expired)
2. New pods cannot be created (`ContainerCreating` with mount/network failures)
3. The machine-approver pod is itself stuck
4. Nobody is available to approve the pending CSRs
5. Deadlock

On **multi-node clusters**, the machine-approver may run on a different node
whose kubelet certs are still valid. That node's machine-approver can approve
CSRs for the affected node, breaking the deadlock. This is why the problem is
**more impactful on SNO**, though not exclusive to it.

---

## What Was Actually Validated

### Proven (HIGH confidence)

1. **Manual CSR approval unblocks the cluster.** On sno-4xlarge-421-4qs5x,
   approving 3 CSRs (`oc adm certificate approve`) led to full cluster recovery:
   - All 34 cluster operators returned to `Available=True`
   - ManagedCluster on hub became `Available=True`
   - Klusterlet reconnected and all addons resumed

2. **CSRs were not auto-approved.** The first 3 CSRs show
   `reason: "KubectlApprove"` (manual). All subsequent CSRs show
   `reason: "AutoApproved"` — the machine-approver only recovered **after**
   manual intervention unblocked the kubelet.

   Timeline on sno-4xlarge-421-4qs5x:
   ```
   19:37:39  csr-qcsdw  kubelet-client    KubectlApprove  (pending 16 min)
   19:52:48  csr-gt5fd  kubelet-client    KubectlApprove
   19:53:53  csr-snv8d  kubelet-serving   KubectlApprove
   19:54:18  csr-ndtd9  apiserver-client  AutoApproved  ← machine-approver recovered
   19:55:32  csr-m47jq  apiserver-client  AutoApproved
   19:56:08  monitoring CSRs              AutoApproved
   ```

3. **The kube-apiserver remains accessible during the deadlock.** It is a static
   pod with its own TLS chain, independent of the kubelet serving cert. You can
   connect via admin kubeconfig and approve CSRs even though regular pods are
   stuck.

4. **Cluster provisioning date matters.** sno-4xlarge-421-4qs5x was only 10h old
   when hibernated — well within the 24h bootstrap cert window documented by
   Red Hat.

### Partially Validated (MEDIUM confidence)

1. **Recovery on long-hibernated clusters is possible but slower.** On
   sno-4xlarge-421-qnr8q (26-day hibernation), CSR approval led to node
   becoming `Ready` and most pods recovering, but deeper cert chain issues
   (kubelet serving cert signed by stale CA) caused `x509: certificate signed
   by unknown authority` errors. The klusterlet pods recovered after being
   deleted and recreated. Full stabilization takes longer.

2. **The machine-approver pod is stuck in ContainerCreating.** Observed directly
   on sno-4xlarge-421-qnr8q (pods in `ContainerCreating` with mount failures
   and `NetworkNotReady`). Not verified on sno-4xlarge-421-4qs5x before
   intervention because CSR approval was done before checking the
   machine-approver pod status.

### Not Validated (needs further investigation)

1. **Whether multi-node clusters in this environment are also affected.** The
   `app-aws-east1-420-hub` clusters are multi-node and some are hibernating, but
   we did not test resume on them.

2. **Whether overnight hibernation (8h) on clusters older than 24h causes the
   same problem.** For clusters with 30-day certs, an 8-hour window should NOT
   cause cert expiration. If users report issues on older clusters after
   overnight-only hibernation, there may be an additional factor.

3. **Whether the OCP 4.14 change to certificate handling** (certs no longer
   templated from bootstrap into machine config files — moved to Ignition/MCD)
   changed the recovery behavior compared to older releases.

---

## Is This SNO-Specific?

**No.** The Red Hat documentation states this applies to ALL OpenShift clusters:

> "You must manually approve the pending node-bootstrapper certificate signing
> requests (CSRs) to recover kubelet certificates."
>
> — [Recovering from expired control plane certificates](https://docs.okd.io/latest/backup_and_restore/control_plane_backup_and_restore/disaster_recovery/scenario-3-expired-certs.html)

However, SNO makes it **significantly worse** because:

1. **No redundancy.** On multi-node clusters, the machine-approver likely runs
   on a different node and can auto-approve CSRs. On SNO, it's on the same
   (only) node, creating a deadlock.
2. **Total cluster outage.** On multi-node clusters, only the affected node goes
   `NotReady`. The rest of the cluster keeps running. On SNO, one node down =
   entire cluster down.
3. **BZ 1763721** documents that the `kubelet-bootstrap-cred-manager` workaround
   (Red Hat's recommended fix for stop/resume) "doesn't work in case of single
   node."

---

## Was the Certificate Lifetime Changed Recently?

**No.** The certificate lifetimes have been consistent across OpenShift 4.x:

- Initial bootstrap cert: 24 hours (since OCP 4.2+)
- Kubelet-managed cert after first rotation: 30 days
- Rotation at 80% of lifetime

What **did change** in OCP 4.14:

> "Certificates are no longer templated from bootstrap into machine
> configuration files. Instead, they are put directly into the Ignition object,
> written onto a disk using the controller config, and handled by the Machine
> Config Daemon (MCD) during regular cluster operation."
>
> — [OCP 4.14 Release Notes](https://docs.redhat.com/en/documentation/openshift_container_platform/4.14/html/release_notes/ocp-4-14-release-notes)

This change improved cert rotation reliability during normal operation but may
have altered recovery behavior after hibernation. This is a candidate
explanation for why earlier releases seemed to handle resume better, but this has
**not been validated** in our investigation.

Another possible reason this was not seen before: the `hibernation-cronjob` may
not have existed in earlier environments, or clusters may have been
manually stopped/started with more care about timing.

---

## Manual Verification Steps

To reproduce and verify this issue on any hibernated cluster:

### Step 1: Resume the Cluster

```bash
export KUBECONFIG=~/collective

# Set powerState to Running
oc patch clusterdeployment.hive <cluster-name> -n <cluster-namespace> \
  --type=merge -p '{"spec":{"powerState":"Running"}}'

# Wait for Hive to transition (watch for Hibernating=False)
oc get clusterdeployment.hive <cluster-name> -n <cluster-namespace> \
  -o jsonpath='{.status.conditions[?(@.type=="Hibernating")].status}'
# Should become "False" within ~3 minutes
```

### Step 2: Get Admin Kubeconfig for Managed Cluster

```bash
# Extract admin kubeconfig
oc get secret -n <cluster-namespace> <cluster-name>-admin-kubeconfig \
  -o jsonpath='{.data.kubeconfig}' | base64 -d > /tmp/mc-kubeconfig.yaml
```

### Step 3: Check for Pending CSRs

```bash
export KUBECONFIG=/tmp/mc-kubeconfig.yaml

# List all CSRs — look for Pending ones
oc get csr

# Check node status — will be NotReady if kubelet certs expired
oc get nodes

# Check if machine-approver is running
oc get pods -n openshift-cluster-machine-approver
```

### Step 4: Approve Pending CSRs

```bash
# Approve all pending CSRs
oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' | xargs oc adm certificate approve

# Wait 30-60 seconds and check for NEW pending CSRs (they appear in waves)
# Repeat until no more Pending CSRs appear
oc get csr | grep Pending

# Verify node becomes Ready
oc get nodes
```

### Step 5: Verify Recovery

```bash
# Check all cluster operators
oc get co

# Check for stuck pods
oc get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded

# Verify from hub (switch back to hub kubeconfig)
export KUBECONFIG=~/collective
oc get managedcluster <cluster-name> \
  -o jsonpath='{.status.conditions[?(@.type=="ManagedClusterConditionAvailable")].status}'
```

### Step 6: Verify CSR Approval Source

```bash
# Confirm which CSRs were manually vs auto-approved
export KUBECONFIG=/tmp/mc-kubeconfig.yaml
oc get csr -o json | jq '.items[] | {
  name: .metadata.name,
  created: .metadata.creationTimestamp,
  reason: .status.conditions[0].reason
}'
```

If the first few CSRs show `KubectlApprove` and later ones show `AutoApproved`,
this confirms the machine-approver recovered only after manual intervention.

---

## Recommended Actions

### Immediate: Prevent New-Cluster Hibernation Failure

Modify the `hibernation-cronjob` to skip clusters provisioned less than 24 hours
ago. Check the `Provisioned` condition timestamp:

```bash
# In the cronjob logic, before patching powerState:
PROVISION_TIME=$(oc get cd "$CD" -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Provisioned")].lastTransitionTime}')
AGE_HOURS=$(( ($(date +%s) - $(date -d "$PROVISION_TIME" +%s)) / 3600 ))
if [ "$AGE_HOURS" -lt 24 ]; then
    echo "Skipping $CD — provisioned $AGE_HOURS hours ago (< 24h)"
    continue
fi
```

### Short-Term: Post-Resume CSR Approval Automation

Create a companion cronjob or script that runs after the 05:00 UTC resume cycle:

1. Wait for clusters to reach `Running` state
2. Connect using admin kubeconfig
3. Approve any pending CSRs
4. Verify pod recovery

### Medium-Term: Deploy kubelet-bootstrap-cred-manager

Red Hat's recommended workaround for clusters that need stop/resume capability:

1. Deploy the `kubelet-bootstrap-cred-manager` DaemonSet in
   `openshift-machine-config-operator` namespace
2. Delete `csr-signer-signer` and `csr-signer` secrets from
   `openshift-kube-controller-manager-operator` namespace
3. This ensures bootstrap credentials are refreshed on every boot

**Caveat:** BZ 1763721 indicates this may not work for SNO clusters. Needs
testing.

### Long-Term: Evaluate Hibernation Strategy

1. Consider whether the cost savings from nightly hibernation justify the
   resume failures
2. If hibernation is retained, implement the CSR approval automation
3. Consider increasing `runningCount` on pools so claimed clusters are not
   hibernated by the pool controller

---

## Open Questions for Further Investigation

1. **Do multi-node clusters in this environment also fail to resume?** Test
   resume on an `app-aws-east1-420-hub` cluster that is currently hibernating.

2. **Does overnight hibernation (8h) fail on clusters older than 24h?** If
   users report issues on clusters with 30-day certs after only overnight
   hibernation, there may be an additional cert-related factor.

3. **Does the `kubelet-bootstrap-cred-manager` DaemonSet work on SNO OCP 4.21?**
   BZ 1763721 was filed against CRC (OCP 4.2 era). It may have been fixed in
   later releases.

4. **Did the OCP 4.14 cert handling change affect resume behavior?** Compare
   resume behavior on a pre-4.14 cluster vs. 4.14+ to see if the cert
   templating change is a factor.

5. **Can Hive be enhanced to auto-approve CSRs on resume?** The Hive
   hibernation docs mention: "In the case that CSRs must be approved for a
   cluster that has had its certificates expired while hibernating, Hive should
   follow similar checks as the cluster machine approver." This suggests the
   Hive team is aware of the need but may not have implemented it.

---

## Confidence Assessment

| Claim | Confidence | Evidence |
|-------|-----------|----------|
| CSR approval fixes resume failure | **HIGH** | Proven on sno-4xlarge-421-4qs5x (full recovery, all 34 operators Available, ManagedCluster Available=True) |
| Machine-approver doesn't auto-approve initially | **HIGH** | CSR audit shows first 3 = KubectlApprove, rest = AutoApproved |
| The kube-apiserver remains reachable (allows CSR approval) | **HIGH** | Demonstrated — connected via admin kubeconfig, approved CSRs, read logs |
| New clusters (<24h) fail because bootstrap cert expires | **HIGH** | sno-4xlarge-421-4qs5x was 10h old when hibernated; aligns with Red Hat's documented 24h requirement |
| Prolonged hibernation (>30d) also causes failure | **HIGH** | sno-4xlarge-421-qnr8q hibernated 26d, 22+ CSRs from node-bootstrapper |
| Machine-approver pod is stuck in ContainerCreating | **MEDIUM** | Observed on qnr8q, not verified on 4qs5x before intervention |
| SNO makes the problem worse (no node redundancy) | **MEDIUM** | Logical (single node = single point of failure), not tested on multi-node |
| Not SNO-exclusive (multi-node also affected) | **MEDIUM** | Red Hat docs say "all clusters" need manual CSR approval; not tested in this env |
| OCP 4.14 cert change affects resume behavior | **LOW** | Plausible but not investigated; could explain "worked in older releases" |
| `hibernate: skip` label (not annotation) is the real protector | **HIGH** | Cronjob source code confirms: skips only CDs with `hibernate: skip` label |

---

## References

- [Hibernating an OpenShift Container Platform cluster (OCP 4.18)](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/backup_and_restore/hibernating-cluster)
- [Recovering from expired control plane certificates (OKD)](https://docs.okd.io/latest/backup_and_restore/control_plane_backup_and_restore/disaster_recovery/scenario-3-expired-certs.html)
- [Enabling OpenShift 4 Clusters to Stop and Resume Cluster VMs (Red Hat Blog)](https://www.redhat.com/en/blog/enabling-openshift-4-clusters-to-stop-and-resume-cluster-vms)
- [Hive: Hibernating Clusters](https://github.com/openshift/hive/blob/master/docs/hibernating-clusters.md)
- [BZ 1693951: TLS errors due to expired kubelet certificates after node shutdown](https://bugzilla.redhat.com/show_bug.cgi?id=1693951)
- [BZ 1763721: Stop and resume doesn't work for single node (CRC)](https://bugzilla.redhat.com/show_bug.cgi?id=1763721)
- [Investigating OpenShift CSR Issues (Red Hat KB)](https://access.redhat.com/solutions/3716861)
- [OCP 4.14 Release Notes — Certificate handling change](https://docs.redhat.com/en/documentation/openshift_container_platform/4.14/html/release_notes/ocp-4-14-release-notes)
