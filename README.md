# Azure PAYG worker MachineSets for OpenShift

This repo holds `MachineSet` manifests that add **PAYG (pay-as-you-go, Azure
Marketplace) worker node pools** to an existing, Azure-hosted OpenShift
cluster — one MachineSet per availability zone (`machineSet-1.yaml`,
`machineSet-2.yaml`, `machineSet-3.yaml`, for zones `1`/`2`/`3` in `eastus`).

They were built and validated by hand against a live OCP 4.22.8 cluster
(cluster ID `zenek-cflt5`), including two rounds of real scale-up/scale-down
testing. See `CLAUDE.md` for the full working notes and troubleshooting
history; this file is the higher-level explanation of *why* these manifests
look the way they do.

## Regular ("BYOS") MachineSet vs. PAYG Marketplace MachineSet

An OpenShift worker node on Azure is always just a VM built from an RHCOS
image. The two flavors below are the *same* `AzureMachineProviderSpec`, and
they differ in exactly one meaningful way: **who is billed for the OpenShift
software entitlement, and how.**

### Regular / BYOS (what `openshift-install` creates by default)

This is what the installer generates automatically at cluster-creation time
(the `<cluster>-worker-eastusN` MachineSets already running on this
cluster). Its image block looks like this:

```yaml
image:
  offer: aro4
  publisher: azureopenshift
  sku: 420-v2
  version: 9.6.20251015
  type: MarketplaceNoPlan
```

- `type: MarketplaceNoPlan` — the VM is built from an Azure Marketplace
  listing, but **no purchase plan is attached**. Azure does not meter any
  extra software charge for it.
- You are billed by Azure for compute/storage/network only.
- The OpenShift entitlement itself is separate: the customer must already
  hold a Red Hat subscription (bought directly from Red Hat, through a
  partner, via Red Hat Cloud Access, CCSP, etc.) that covers these nodes.
  This is the "Bring Your Own Subscription" (BYOS) model — Azure has no idea
  you're running OpenShift; it's just VMs.
- Nothing needs to be "accepted" before applying — there's no Marketplace
  terms/plan agreement involved.

### PAYG Marketplace (`machineSet-*.yaml` in this repo)

```yaml
image:
  offer: 'rh-ocp-worker'
  publisher: 'redhat'
  sku: 'rh-ocp-worker'
  version: '9.6.2026030314'
  type: MarketplaceWithPlan
```

- `type: MarketplaceWithPlan` tells Azure this VM carries a **Marketplace
  purchase plan** (`rh-ocp-worker` / `rh-ocp-worker` / `redhat`). Azure
  meters an additional per-vCPU-hour software charge for every hour the VM
  runs, on top of normal compute/storage/network costs.
- No separate Red Hat subscription contract is required — the OpenShift
  entitlement is rented hourly, bundled straight into the Azure invoice.
  Red Hat gets paid through Azure's marketplace revenue share; you never
  deal with Red Hat billing directly for these nodes.
- Marketplace terms must be **accepted once per Azure subscription** before
  the first VM can be created:
  ```sh
  az vm image terms accept --publisher RedHat --offer rh-ocp-worker --plan rh-ocp-worker
  ```
  Without this, Azure rejects VM creation outright. (The `az` CLI's
  `--publisher` flag is case-insensitive here — `RedHat`/`redhat` both hit
  the same terms record, confirmed via `az vm image terms show`. It's the
  in-VM Marketplace `plan` object Azure receives that's case-sensitive, not
  this CLI call. See the region table below for the EMEA equivalent.)
- **`publisher` must be lowercase (`redhat`)** — this is a hard requirement
  discovered by direct testing, not just documentation nitpicking. Azure
  Marketplace plan agreements are case-sensitive; `RedHat` (the display-case
  form used by the plain image reference) makes Azure reject the VM with
  *"the part number in the purchase information is not as expected... Plan
  object's properties are case-sensitive"* even though the underlying image
  itself resolves fine either way.
- **`type: MarketplaceWithPlan` is what actually causes Azure to receive
  plan information at all.** A standalone top-level `plan:` block
  (`name`/`product`/`publisher`) is *not* read by this cluster's machine-api
  and is silently dropped — see `CLAUDE.md` for how this was proven.
- This cluster additionally runs Azure's **Managed Boot Images** feature in
  `Automatic` mode for all MachineSets. It reconciles every MachineSet's
  `image` block on its own schedule, and it needs `image.type` to be a
  recognized enum value to know how to treat the image as a marketplace
  variant — omit it and the MachineSet sits in a `Degraded` state
  (`could not determine azure marketplace variant, cannot update boot
  images`) rather than failing loudly on the next scale-up.

Everything else — `vnet`, `subnet`, `resourceGroup`, `managedIdentity`,
`publicLoadBalancer`, `osDisk`, `vmSize`, labels/selectors — is identical
between the two flavors. Only the `image` block (and the billing consequence
that comes with it) differs.

## Choosing between offers: OCP vs. OKE vs. OPP

`rh-ocp-worker` isn't the only PAYG worker offer Red Hat publishes on Azure
Marketplace. There are three, one per Red Hat OpenShift subscription tier,
and we confirmed live (via `az vm image list-offers --publisher RedHat`)
that all three exist side by side under the same `RedHat`/`redhat-limited`
publishers used in this repo:

| Offer | Subscription tier | What it adds over the tier below |
|---|---|---|
| `rh-oke-worker` | **OpenShift Kubernetes Engine (OKE)** | Entry tier — core OpenShift/Kubernetes platform only (console, CLI, core platform support). No bundled add-on products. |
| `rh-ocp-worker` | **OpenShift Container Platform (OCP)** — used by this repo | Full platform tier — adds the full OpenShift feature set (builds, routes, integrated registry, full Operator catalog, developer tooling) that OKE doesn't include. |
| `rh-opp-worker` | **OpenShift Platform Plus (OPP)** | Premium bundle — everything in OCP, plus Red Hat Advanced Cluster Management, Advanced Cluster Security, and Quay bundled into the same per-core-hour meter instead of licensed separately. |

> The tier descriptions above are Red Hat's published subscription
> packaging, not something derivable from the Azure image metadata itself —
> unlike the rest of this doc, that part isn't independently re-verified
> here. What *is* independently verified below is the mechanics of switching
> offers, and that all three tiers are billed as distinct, separately-metered
> Marketplace products.

**The manifest diff between tiers is exactly `image.offer` and
`image.sku`** — everything else (`vnet`, `subnet`, `resourceGroup`,
`managedIdentity`, `vmSize`, labels, `type: MarketplaceWithPlan`) stays the
same:

```yaml
image:
  offer: 'rh-oke-worker'    # or rh-ocp-worker / rh-opp-worker
  publisher: 'redhat'
  sku: 'rh-oke-worker'      # matches the offer (or '-gen1' for Hyper-V gen1)
  version: '9.6.2026030314' # same version catalog exists for all three offers
  type: MarketplaceWithPlan
```

We confirmed the derived Marketplace `plan` follows the exact same pattern
for all three (`az vm image show ... --query plan`, same `version`
`9.6.2026030314` for each):

```
rh-oke-worker → plan: {name: rh-oke-worker, product: rh-oke-worker, publisher: redhat}
rh-ocp-worker → plan: {name: rh-ocp-worker, product: rh-ocp-worker, publisher: redhat}
rh-opp-worker → plan: {name: rh-opp-worker, product: rh-opp-worker, publisher: redhat}
```

so nothing else in this repo's `image.type: MarketplaceWithPlan` /
lowercase-`publisher` mechanism changes when switching tiers — it's the same
gotchas (case-sensitive plan publisher, Managed Boot Images needing
`image.type`) for all three.

**What does change, and needs a deliberate step per offer: Marketplace terms
acceptance is per-offer, not per-publisher.** We checked
`az vm image terms show` for this subscription and found `rh-ocp-worker`
terms already accepted, but `rh-oke-worker` and `rh-opp-worker` both
`accepted: false` — accepting OCP's terms does **not** cover the other two
tiers, even though they share the same publisher. Before pointing a
MachineSet at `rh-oke-worker` or `rh-opp-worker` for the first time:

```sh
az vm image terms accept --publisher redhat --offer rh-oke-worker --plan rh-oke-worker
az vm image terms accept --publisher redhat --offer rh-opp-worker --plan rh-opp-worker
```

(Or just run `accept-terms-all.sh` — see below — and skip tracking which
offers have been accepted.)

Picking the wrong tier is a **billing decision, not just a technical one**:
each offer is a separately-metered Marketplace product, priced to reflect
what's entitled on top of the base platform — OKE cheapest per vCPU-hour,
OPP most expensive (it's billing you for ACM/ACS/Quay entitlement bundled
in, whether or not those nodes actually run any of those workloads). This
repo intentionally targets `rh-ocp-worker`; swap the offer only if the
workload actually needs the entitlement difference, since Azure has no way
to tell after the fact that a node provisioned as OPP never used the extra
products it was billed for. Check current per-tier pricing on the Azure
Marketplace listing or in Azure Cost Management before committing — none of
the `az vm image` commands above return price, only catalog/plan metadata.

## Region differences: North America vs. EMEA

The `rh-ocp-worker` offer is published under **two different Marketplace
publisher IDs** depending on where the cluster runs — this isn't a casing
variant of the same publisher, it's a genuinely separate catalog entry. We
confirmed both exist side by side via `az vm image list --publisher RedHat
--offer rh-ocp-worker --sku rh-ocp-worker --all --location eastus`, which
returned entries under both `RedHat` and `redhat-limited`:

```
RedHat:rh-ocp-worker:rh-ocp-worker:9.6.2026030314
redhat-limited:rh-ocp-worker:rh-ocp-worker:413.92.2023101700
```

| | North America (tested — `eastus`) | EMEA |
|---|---|---|
| `image.publisher` (manifest) | `redhat` | `redhat-limited` |
| Terms-accept command | `az vm image terms accept --publisher redhat --offer rh-ocp-worker --plan rh-ocp-worker` | `az vm image terms accept --publisher redhat-limited --offer rh-ocp-worker --plan rh-ocp-worker` |

Everything else — `offer: rh-ocp-worker`, `sku: rh-ocp-worker` (or
`rh-ocp-worker-gen1`), `type: MarketplaceWithPlan` — stays the same; only the
publisher changes. Since `image.type: MarketplaceWithPlan` derives the
Marketplace plan directly from the `image` block (see above), switching
`publisher` to `redhat-limited` should be the only manifest edit needed for
an EMEA region — but **this has not been run against a live EMEA cluster**,
only cross-checked against the Marketplace catalog. Before relying on it:

- Confirm the region actually maps to the EMEA catalog — Azure decides this
  by the subscription/region, not by anything you set in the manifest, so
  don't assume `redhat-limited` is correct just because the cluster is
  geographically in Europe. If in doubt, run the `az vm image list` command
  above with `--location <your-region>` and see which publisher(s) actually
  return results for `rh-ocp-worker`.
- The `az vm image terms accept` publisher must match whichever
  `image.publisher` you put in the manifest — an accepted-terms agreement
  for `redhat` does not cover `redhat-limited` or vice versa, since Azure
  tracks agreements per exact `publisher:offer:plan` tuple.
- Re-verify the available `version` values for `redhat-limited` separately —
  the two publishers do not necessarily publish the same version list on the
  same schedule (our `eastus` catalog snapshot shows `redhat-limited` lagging
  behind `RedHat` by several releases).

Rather than tracking which publisher's terms have been accepted, see
`accept-terms-all.sh` below — it accepts both up front so the region a
cluster lands in stops mattering for this step.

## Accepting Marketplace terms for every offer/region up front

The two sections above establish two independent axes that both feed into
which `az vm image terms accept` call you need: which **offer** (OKE / OCP /
OPP) and which **publisher** (`redhat` for North America, `redhat-limited`
for EMEA) — six combinations in total. Figuring out which one(s) apply to a
given cluster, and remembering that acceptance doesn't carry over between
offers or between the two publishers, is easy to get wrong.

`accept-terms-all.sh` in this repo sidesteps that entirely — it just accepts
all six:

```sh
# US
az vm image terms accept --publisher redhat --offer rh-opp-worker --plan rh-opp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat --offer rh-ocp-worker --plan rh-ocp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat --offer rh-oke-worker --plan rh-oke-worker --query "{accepted: accepted}" -o yaml

# EMEA
az vm image terms accept --publisher redhat-limited --offer rh-opp-worker --plan rh-opp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat-limited --offer rh-ocp-worker --plan rh-ocp-worker --query "{accepted: accepted}" -o yaml
az vm image terms accept --publisher redhat-limited --offer rh-oke-worker --plan rh-oke-worker --query "{accepted: accepted}" -o yaml
```

**A customer can just run this script once per Azure subscription and stop
worrying about which region their cluster is in** — it covers OKE/OCP/OPP
under both the North America and EMEA publishers unconditionally, so it's
correct regardless of whether the cluster ends up in `eastus`, an EMEA
region, or moves between them later. Accepting terms for an offer/region
combination the cluster never uses is harmless: `az vm image terms accept`
only records an agreement, it doesn't provision anything or start any
billing meter by itself — the meter only starts once a VM is actually
created against that offer. It's also safe to re-run; accepting
already-accepted terms just returns `accepted: true` again.

This only needs to run **once per Azure subscription**, not once per
cluster or per MachineSet apply — after that, every combination of offer and
region in this repo is pre-cleared and scaling any of the `machineSet-*.yaml`
MachineSets up will not be blocked on a terms error.

## OCP version compatibility

| OCP version | Result |
|---|---|
| 4.22.8 | **Works** — validated end-to-end in this repo (real node reached `Running`/`Ready`) with `image.type: MarketplaceWithPlan` + lowercase `publisher`. |
| 4.20 | **Fails** — tested separately; scale-up did not succeed. |

`CLAUDE.md`'s original note that "OCP 4.20 does not support the `plan`
field" undersells the actual gap: on 4.22.8 we proved the standalone `plan:`
block is dead weight regardless of version — the field that matters is
`image.type: MarketplaceWithPlan`, and *that* mechanism (plus the Managed
Boot Images reconciliation it interacts with) is what genuinely requires a
newer control plane. If you need this to work on 4.20, don't assume adding
`image.type` alone is sufficient — the failure there hasn't been root-caused
the way the 4.22.8 one was in this repo (no access to a 4.20 cluster to
repeat the binary-level investigation), so treat 4.20 as **unsupported by
these manifests** rather than "needs one more tweak." **4.22+ is the floor
until proven otherwise on an actual 4.20/4.21 cluster.**

## Documentation gap analysis

The intended reference for this work is Red Hat's [*Installing on Azure —
Installer-provisioned infrastructure*, OCP 4.22, "Using the Azure Marketplace
offering"](https://docs.redhat.com/en/documentation/openshift_container_platform/4.22/html/installing_on_azure/installer-provisioned-infrastructure#installing-azure-customizations).

> **Access note:** this environment could not fetch `docs.redhat.com`
> directly (it returns HTTP 403 to non-browser clients, and an archive.org
> mirror wasn't reachable either). The analysis below is based on a
> text-extraction proxy and search-engine excerpts of the live page, cross
> checked against the actual `openshift/api` schema pulled from the running
> 4.22.8 machine-api binaries and against real, reproduced VM creation
> failures. Verify the exact current wording yourself before quoting it
> externally — treat this as "what's misleading in practice," not a
> line-by-line copyedit.

What the doc gets right, and where it's aimed:

- It correctly documents `publisher`/`offer`/`sku`/`version` for the
  `rh-ocp-worker` offer, the North America (`redhat`) vs. EMEA
  (`redhat-limited`) publisher split, and the gen1 vs. gen2 (`rh-ocp-worker`
  vs. `rh-ocp-worker-gen1`) SKU distinction.
- It correctly scopes the requirement to **compute nodes only** — control
  plane and infra nodes don't carry an OCP subscription requirement and
  should keep using the plain RHCOS image.
- It correctly documents the one-time `az vm image terms accept` step.

Where it's genuinely misleading for anyone in this repo's situation
(hand-authoring or maintaining a `MachineSet` after the cluster already
exists):

1. **It documents `install-config.yaml`, not a raw MachineSet.** The whole
   procedure is written for *initial cluster installation*: you set
   `compute[].platform.azure.osImage.{publisher,offer,sku,version}` in
   `install-config.yaml` *before* running `openshift-install create
   cluster`, and the installer's own logic builds the resulting MachineSet
   for you — quietly setting `image.type: MarketplaceWithPlan` and the
   correct lowercase publisher as part of that generation. Nothing in this
   chapter tells you how to hand-write a `MachineSet` for an *additional*
   zone/pool on an *already-running* cluster, which is exactly what this
   repo does. The chapter's silence on `image.type` isn't a doc bug in
   isolation — it's a scope mismatch: the field the installer sets for you
   automatically is never surfaced because the doc assumes you'll never need
   to write it by hand. Anyone following this chapter as a template for a
   post-install MachineSet will reproduce our first failure
   (`VMMarketplaceInvalidInput`) because the doc gives no reason to add
   `type` at all.
2. **No mention of the Marketplace plan's case sensitivity.** Nowhere does
   the doc warn that `publisher` must be lowercase for the plan to be
   accepted, even though the image-reference `publisher` and the
   plan-agreement `publisher` are the same field with different casing
   rules depending on context. This is the kind of thing that only surfaces
   as an opaque Azure API error, which is exactly what happened here.
3. **Older Red Hat material (e.g. the "Installing OpenShift using Azure
   Marketplace" Customer Portal article) shows an explicit top-level
   `plan:` block** (`name`/`product`/`publisher`) as something you add to
   the MachineSet yourself. That pattern predates (or targets a different
   code path than) the `image.type` mechanism this cluster's machine-api
   actually uses — on OCP 4.22.8 that standalone `plan:` block is silently
   ignored, with zero warning or log line anywhere. Mixing guidance from
   that older article with the 4.22 install-config-based chapter is exactly
   how this repo's manifests originally ended up with a dead `plan:` block
   instead of the field that actually matters. Red Hat's docs don't cross
   reference these two so a reader has no signal that one has superseded
   the other.
4. **No mention of Managed Boot Images interaction.** Nothing in the
   Marketplace chapter or the machine-management docs flags that a cluster
   with Managed Boot Images enabled (default-on in recent 4.y releases) will
   actively reconcile/overwrite a hand-authored MachineSet's `image` block,
   and will mark it `Degraded` — not failed — if it can't classify the
   image variant. That distinction matters operationally: a `Degraded`
   MachineSet with `replicas: 0` gives no indication anything is wrong until
   you scale it up and get a confusing Azure-side VM error instead of a
   clear cluster-side one.

**Net effect:** the doc is accurate for what it covers (install-time
configuration) but doesn't cover this repo's use case (post-install,
hand-authored MachineSets) at all, and the fields that make the difference
between "works" and `VMMarketplaceInvalidInput` are exactly the ones left
implicit. `CLAUDE.md` in this repo documents the fields explicitly for that
reason.

## What to expect on the Azure bill

If you scale these MachineSets up, here's what actually shows up on the
Azure invoice, per worker node:

- **Standard Azure infrastructure costs** — VM compute (`Standard_D8s_v3`
  in these manifests), the OS/managed disks, the NIC, load balancer and
  bandwidth usage, exactly as for any other Azure VM. This part is identical
  to a BYOS worker.
- **An additional Marketplace software meter, billed hourly per running
  VM, for as long as the VM is powered on** — this is the "pay-as-you-go"
  OpenShift entitlement fee. It appears as a separate line item from
  Microsoft/the Marketplace on the same Azure invoice (not a separate Red
  Hat invoice), typically priced per vCPU-hour. Stopping or deleting the VM
  stops this meter; there's no separate subscription to cancel.
- **No upfront Red Hat contract, PO, or account tie-in is required** to
  legally run these nodes — accepting the Marketplace terms once per
  subscription (`az vm image terms accept`) is the entire "signup." This is
  the main practical advantage of PAYG over BYOS: you can burst extra,
  fully-entitled OpenShift capacity into a cluster without negotiating a
  subscription change first, at the cost of a higher hourly rate than a
  pre-purchased BYOS subscription typically works out to.
- Because control plane and infra nodes never need this image, only the
  worker nodes created from *these* manifests carry the extra meter — mixing
  BYOS and PAYG worker pools in the same cluster (as this cluster does) is
  supported and normal; you pay the marketplace premium only on the
  MachineSets that opt into it.
- `replicas: 0` means **zero of this extra cost** until you actually scale a
  pool up — the MachineSets existing in the cluster with no running Machines
  cost nothing beyond the object itself.

If cost predictability matters more than burst flexibility, a BYOS
subscription is typically cheaper for capacity you know you'll run
continuously; PAYG is the right tool for short-lived, unplanned, or
trial capacity where negotiating a subscription isn't worth the friction.
