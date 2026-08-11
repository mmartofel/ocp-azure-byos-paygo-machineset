# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repository is

A set of OpenShift `MachineSet` manifests that define PAYG (Azure Marketplace)
worker node pools for an Azure-hosted OpenShift cluster in region `eastus`. The
manifests target the `rh-ocp-worker` Marketplace offer from RedHat.

## Files

- `machineSet-1.yaml`, `machineSet-2.yaml`, `machineSet-3.yaml` — one MachineSet
  per Azure availability zone (`zone: '1'`, `'2'`, `'3'`). The files are
  otherwise identical; the only differences between them are:
  - `spec.providerSpec.value.zone`
  - the MachineSet name suffix `worker-eastusN-paygo` (in `metadata.name`,
    the selector `matchLabels`, and the template `labels`).

## Key facts that span the files

- **`replicas: 0`** — all three sets start at zero. Scale up manually or via
  cluster-autoscaler. The autoscaler capacity annotations
  (`capacity.cluster-autoscaler.kubernetes.io/*`) must be kept in sync with
  `vmSize`.
- **Cluster identity is embedded everywhere.** The cluster ID (currently
  `zenek-cflt5`) appears in labels, selectors, VNet/subnet/resource-group/
  load-balancer names, and managed identity. Every occurrence must change
  consistently when adapting to a new cluster — a single mismatch causes the
  MachineSet to fail to adopt its Machines.
- **Azure Marketplace plan info is required, but NOT via a top-level `plan:`
  block.** A standalone `providerSpec.value.plan:` block (name/product/publisher)
  is silently dropped — confirmed by direct testing (2026-08-11, OCP 4.22.8):
  even applying the raw MachineSet leaves `spec.template.spec.providerSpec.value.plan`
  empty, with no warning anywhere. The actual mechanism on this cluster is the
  **Managed Boot Images** feature (`oc get machineconfiguration cluster -o
  jsonpath='{.status.bootImageSkewEnforcementStatus}'` — `mode: Automatic`,
  `machineManagers: resource: machinesets, selection: mode: All`). It reconciles
  every MachineSet's `image` block automatically, and to do that it must be able
  to classify the image as a recognized "marketplace variant" — which requires
  an explicit `image.type` field:
  ```yaml
  image:
    offer: 'rh-ocp-worker'
    publisher: 'redhat'   # lowercase — Azure's Plan.publisher is case-sensitive;
                           # 'RedHat' produces VMMarketplaceInvalidInput ("part
                           # number ... not as expected") even though the plain
                           # image reference itself resolves fine either way.
    sku: 'rh-ocp-worker'
    version: '9.6.2026030314'
    type: MarketplaceWithPlan   # required — without it the boot-image
                                 # controller can't determine the marketplace
                                 # variant and marks the MachineSet Degraded
                                 # (`could not determine azure marketplace
                                 # variant, cannot update boot images`), and the
                                 # controller silently strips plan/type info on
                                 # every reconcile until this is set correctly.
  ```
  No separate `plan:` block is needed or honored — the actuator derives the
  Azure VM's purchase-plan info from `image` once `type: MarketplaceWithPlan`
  is set. Do not resurrect a top-level `plan:` block; it does nothing.

  Because Managed Boot Images is in `Automatic` mode, the controller may also
  silently rewrite `image.version` to whatever it considers the pinned/correct
  boot image for the cluster's installed OCP version — don't be surprised if
  the applied version differs from what's in the file after a reconcile; this
  is expected, not a bug in the manifests.

  These manifests require **OCP 4.22+** for the `AzureMachineProviderSpec`
  Azure provider to support `image.type: MarketplaceWithPlan` at all.

## Adapting to a new cluster

When a new cluster is provisioned, find and replace every occurrence of the old
cluster ID. The cluster ID appears in:

```
metadata.name
metadata.labels (3 labels)
spec.selector.matchLabels (2 labels)
spec.template.metadata.labels (4 labels)
providerSpec.value.networkResourceGroup
providerSpec.value.publicLoadBalancer
providerSpec.value.vnet
providerSpec.value.resourceGroup
providerSpec.value.managedIdentity
providerSpec.value.subnet
```

Fastest way to find the cluster ID of the new cluster:

```sh
oc -n openshift-machine-api get machinesets -o jsonpath='{.items[0].metadata.labels.machine\.openshift\.io/cluster-api-cluster}'
```

Then replace all occurrences across all three files (example — replace `zenek-cflt5` with `newcluster-xxxxx`):

```sh
sed -i '' 's/zenek-cflt5/newcluster-xxxxx/g' machineSet-1.yaml machineSet-2.yaml machineSet-3.yaml
```

Also update `image.version` to the latest available `rh-ocp-worker` image for
the target region:

```sh
az vm image list --publisher RedHat --offer rh-ocp-worker --sku rh-ocp-worker --all -o table --location eastus
```

Older images use the `4.<minor>.YYYYMMDDHHMM` format tied to the OCP release.
As of this writing the offer's newest images (e.g. `9.6.2026030314`) have
switched to a `<RHEL-major>.<RHEL-minor>.YYYYMMDDHHMM` scheme instead — the
`4.x` line tops out at `4.18` and is stale. Pick whichever is the newest
*active* version at apply time rather than assuming the `4.<minor>` pattern
matches the cluster's OCP minor version.

## Working with these manifests

```sh
# Marketplace terms must be accepted once per subscription before applying
az vm image terms accept --publisher RedHat --offer rh-ocp-worker --plan rh-ocp-worker

# Dry-run validate without applying
oc apply --dry-run=server -f machineSet-1.yaml

# Apply all three zones
oc apply -f machineSet-1.yaml -f machineSet-2.yaml -f machineSet-3.yaml

# Inspect live state
oc -n openshift-machine-api get machinesets
oc -n openshift-machine-api get machines -l machine.openshift.io/cluster-api-machineset=<name>

# Scale up to test
oc -n openshift-machine-api scale machineset <name> --replicas=1

# Check for provisioning errors on a failed machine
oc -n openshift-machine-api get machine <name> -o jsonpath='{.status.errorMessage}'
az vm get-instance-view -g <rg> -n <vm-name> --query 'instanceView.statuses' -o table
```

When editing one zone's file, apply the same change to the other two to keep
zones symmetric.
