# Hibernation Resume Failure — Quick Guide

## The Issue

When the `hibernation-cronjob` (runs at 23:00 UTC) hibernates a cluster that
was **provisioned less than 24 hours ago**, the cluster's initial kubelet
bootstrap certificate expires during hibernation. On resume, the kubelet cannot
authenticate to the API server, creates Certificate Signing Requests (CSRs), but
the `cluster-machine-approver` pod — which auto-approves those CSRs — is itself
stuck because the kubelet can't start containers without valid certs. Result:
the entire cluster is stuck. Hive reports it as "Running" but the console,
workloads, and all pods are broken.

Clusters older than 24h have 30-day kubelet certs and are safe for overnight
hibernation. Clusters hibernated for more than ~25 days can also hit this issue
when those 30-day certs expire.

## Manual Recovery Steps

### 1. Resume the cluster (if not already running)

```bash
export KUBECONFIG=~/collective

oc patch clusterdeployment.hive <CLUSTER> -n <CLUSTER> \
  --type=merge -p '{"spec":{"powerState":"Running"}}'

# Wait ~3 minutes for Hive to start the EC2 instance
watch oc get cd <CLUSTER> -n <CLUSTER> \
  -o jsonpath='{.status.conditions[?(@.type=="Hibernating")].status}'
# Wait until: False
```

### 2. Get admin kubeconfig for the managed cluster

```bash
oc get secret -n <CLUSTER> <CLUSTER>-admin-kubeconfig \
  -o jsonpath='{.data.kubeconfig}' | base64 -d > /tmp/mc-kubeconfig.yaml

export KUBECONFIG=/tmp/mc-kubeconfig.yaml
```

### 3. Approve pending CSRs

```bash
# Check for pending CSRs
oc get csr | grep Pending

# Approve all pending CSRs
oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' \
  | xargs oc adm certificate approve

# Wait 30 seconds — new CSRs appear in waves after the first batch is approved
sleep 30
oc get csr | grep Pending

# Repeat until no more Pending CSRs appear (usually 2-3 rounds)
```

### 4. Verify recovery

```bash
# Node should become Ready
oc get nodes

# All cluster operators should show Available=True
oc get co

# Check from hub
export KUBECONFIG=~/collective
oc get managedcluster <CLUSTER> \
  -o jsonpath='{.status.conditions[?(@.type=="ManagedClusterConditionAvailable")].status}'
# Should show: True (may take 1-2 minutes for klusterlet lease renewal)
```

If klusterlet pods are stuck in `ContainerCreating` after CSR approval, delete
them to force recreation:

```bash
export KUBECONFIG=/tmp/mc-kubeconfig.yaml
oc delete pod -n open-cluster-management-agent --all
# New pods should come up Running within 15 seconds
```

## Red Hat Documentation Reference

From [Hibernating an OpenShift Container Platform cluster (OCP 4.18)](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/backup_and_restore/hibernating-cluster):

> You can hibernate your OpenShift Container Platform cluster for up to 90 days
> and expect it to resume successfully. **You must wait at least 24 hours after
> cluster installation before hibernating your cluster to allow for the first
> certification rotation.**

### Rationale

OpenShift installs master kubelets with a **one-time bootstrap certificate that
is valid for only 24 hours**. This is a security measure — because bootstrap
certs cannot be revoked, they are made short-lived to limit exposure. At the
24-hour mark, the kubelet automatically rotates to a new certificate with
**30-day validity**. If the cluster is hibernated before this rotation occurs,
the 24-hour cert expires while the cluster is stopped, and the kubelet cannot
authenticate on resume.

After the first rotation completes (>24h), the 30-day certs make overnight
hibernation safe. The risk only returns if the cluster is hibernated for longer
than the cert validity period.

## Protecting New Clusters from the CronJob

The `hibernation-cronjob` runs the compiled binary `./action` from
`quay.io/jpacker/hibernation-curator:latest`. Since we cannot modify the binary,
the approach is a **companion CronJob** that runs 5 minutes before the
hibernation job and adds the `hibernate: skip` label to any ClusterDeployment
provisioned less than 24 hours ago.

### Option A: Pre-Hibernation Guard CronJob (recommended)

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: hibernation-guard
  namespace: acm-observability-usa
spec:
  schedule: "55 22 * * 0-6"   # Runs at 22:55 UTC, 5 min before hibernation
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: hibernator   # Same SA as the hibernation cronjob
          restartPolicy: Never
          containers:
          - name: guard
            image: quay.io/openshift/origin-cli:latest
            command:
            - /bin/bash
            - -c
            - |
              NOW=$(date +%s)
              MIN_AGE_HOURS=24

              echo "=== Hibernation Guard ==="
              echo "Checking for ClusterDeployments provisioned < ${MIN_AGE_HOURS}h ago"
              echo ""

              # Get all installed CDs without hibernate: skip label
              for CD_INFO in $(oc get clusterdeployment.hive -A \
                -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}/{.status.conditions[?(@.type=="Provisioned")].lastTransitionTime}/{.metadata.labels.hibernate}{"\n"}{end}' \
                2>/dev/null); do

                NS=$(echo "$CD_INFO" | cut -d/ -f1)
                NAME=$(echo "$CD_INFO" | cut -d/ -f2)
                PROV_TIME=$(echo "$CD_INFO" | cut -d/ -f3)
                LABEL=$(echo "$CD_INFO" | cut -d/ -f4)

                # Skip if already has hibernate: skip
                [ "$LABEL" = "skip" ] && continue

                # Skip if not provisioned (no timestamp)
                [ -z "$PROV_TIME" ] && continue

                # Calculate age
                PROV_EPOCH=$(date -d "$PROV_TIME" +%s 2>/dev/null) || continue
                AGE_HOURS=$(( (NOW - PROV_EPOCH) / 3600 ))

                if [ "$AGE_HOURS" -lt "$MIN_AGE_HOURS" ]; then
                  echo "Protecting $NAME (age: ${AGE_HOURS}h) — adding hibernate=skip"
                  oc label clusterdeployment.hive "$NAME" -n "$NS" \
                    hibernate=skip --overwrite
                fi
              done

              echo ""
              echo "Done."
```

### Option B: Post-Resume Label Cleanup (companion to Option A)

Add a second CronJob at 05:05 UTC to remove the temporary `hibernate: skip`
label from clusters that have now passed the 24h mark:

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: hibernation-guard-cleanup
  namespace: acm-observability-usa
spec:
  schedule: "5 5 * * 0-6"   # Runs at 05:05 UTC, after the resume cycle
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: hibernator
          restartPolicy: Never
          containers:
          - name: cleanup
            image: quay.io/openshift/origin-cli:latest
            command:
            - /bin/bash
            - -c
            - |
              NOW=$(date +%s)

              echo "=== Hibernation Guard Cleanup ==="
              echo "Removing hibernate=skip from clusters now > 24h old"
              echo ""

              for CD_INFO in $(oc get clusterdeployment.hive -A \
                -l hibernate=skip \
                -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}/{.status.conditions[?(@.type=="Provisioned")].lastTransitionTime}{"\n"}{end}' \
                2>/dev/null); do

                NS=$(echo "$CD_INFO" | cut -d/ -f1)
                NAME=$(echo "$CD_INFO" | cut -d/ -f2)
                PROV_TIME=$(echo "$CD_INFO" | cut -d/ -f3)

                [ -z "$PROV_TIME" ] && continue

                PROV_EPOCH=$(date -d "$PROV_TIME" +%s 2>/dev/null) || continue
                AGE_HOURS=$(( (NOW - PROV_EPOCH) / 3600 ))

                if [ "$AGE_HOURS" -ge 24 ]; then
                  echo "Removing skip from $NAME (age: ${AGE_HOURS}h)"
                  oc label clusterdeployment.hive "$NAME" -n "$NS" \
                    hibernate-
                fi
              done

              echo ""
              echo "Done."
```

**Important caveat with Option B:** This will remove `hibernate: skip` labels
that were set by the guard job, but also labels set manually by users who want
their clusters permanently exempt. To avoid this, use a **different label** for
the guard (e.g., `hibernate-guard: new-cluster`) and modify the hibernation
curator to also check for this label. Alternatively, use an annotation instead
of a label to track guard-protected clusters.

### Option C: Simpler — just add the label to the ClusterPool

If all clusters from a pool should always skip the first hibernation cycle, you
could add `hibernate: skip` as a default label in the ClusterPool spec and have
users remove it after 24h. This is operationally simpler but requires user
action.
