# OPI TSC proposal — Minimal VendorProvider SPI (v0)

**Status:** Draft for discussion  
**Companion context:** `opi-nvidia-dpf-adapter` stays out-of-tree  
**Hard constraint:** Intel and Marvell operations must not change

---

## One sentence

If `DpuOperatorConfig` selects a vendor that **requires** an external provider,
a `VendorProvider` for that vendor must be **Available**; that provider owns
lifecycle + translation and must **not** write `Ready`. Intel and Marvell set
`requiresProvider=false` and keep today’s in-tree VSP/daemon path.

---

## Problem

- Intel / Marvell are handled **inside** `dpu-operator` (daemon + VSP).
- NVIDIA needs a **separate control plane** (DPF) plus CR translation.
- Merging the NVIDIA adapter into `dpu-operator` is undesirable.
- Users should still apply **only OPI CRs** (transparent UX).

Today the companion works by watching the same CRs. What is missing is a
**documented, optional handshake** so core can discover the provider and
reserve status ownership — without affecting Path A vendors.

---

## Architecture

```text
                    User (OPI CRs only)
         DpuOperatorConfig / DataProcessingUnit / SFC
                            |
            +---------------+---------------+
            |                               |
   Path A (unchanged)              Path B (additive)
   Intel / Marvell                 NVIDIA (etc.)
            |                               |
   dpu-operator                    dpu-operator
   daemon + in-tree VSP            discover VendorProvider
            |                               |
   device / CNI / SFC pods         companion Deployment
                                   LCM + FieldMapping + VSP
                                   → DPF (out-of-tree)
```

| | Path A Intel/Marvell | Path B NVIDIA |
|---|---|---|
| `VendorProvider` required? | **No** | **Yes** |
| Who installs vendor stack? | N/A (in-tree) | Companion |
| Who writes `Ready`? | Daemon (today) | Daemon (today) |
| Who writes vendor conditions? | N/A | Companion |
| User API change? | **None** | Still OPI CRs only |

---

## Control flow

### Intel / Marvell (no change)

1. Apply `DpuOperatorConfig` (as today).
2. Core starts daemon / VSP — **no** `VendorProvider` lookup.
3. Existing node labels, DPU objects, SFC → pod path unchanged.
4. `Ready` remains daemon-owned.

### NVIDIA (transparent additive path)

1. Install/profile deploys companion (packaging; not a new user API).
2. Companion creates `VendorProvider/nvidia` with `Available=True`.
3. User sets vendor to nvidia on `DpuOperatorConfig` (existing enablement).
4. Core gates: provider Available? If not → clear condition (“provider missing”).
5. Companion: EnsureInstalled DPF, translate children, write `VendorOperator*` / `DPFReady` only.

---

## Minimal SPI surface (v0)

### 1. `VendorProvider` CRD

```yaml
apiVersion: config.openshift.io/v1   # or agreed OPI group
kind: VendorProvider
metadata:
  name: nvidia
spec:
  vendor: nvidia
  capabilities: [lifecycle, translate]
  endpoint: ""    # v0 empty = watch same OPI CRs (no RPC)
status:
  conditions:
  - type: Available
    status: "True"
    reason: Running
```

### 2. Core capability table

| Vendor | `requiresProvider` | Behavior |
|---|---|---|
| `intel` | `false` | Never look up `VendorProvider` |
| `marvell` | `false` | Never look up `VendorProvider` |
| `nvidia` | `true` | Require `VendorProvider` Available |
| `amd` (later) | likely `true` | Same pattern |

### 3. Condition writer rules (shared schema)

| Condition | Writer | Rule |
|---|---|---|
| `Ready` | Daemon | Providers **must not** write |
| `VendorProviderAvailable` | Core | Only for `requiresProvider` vendors |
| `VendorOperatorSupported` / `VendorOperatorReady` | Provider | Lifecycle |
| Vendor-scoped e.g. `DPFReady` | Provider | Translation |

### Explicitly out of v0

- Helm/OLM in `dpu-operator`
- FieldMapping engine in core
- Merging NVIDIA adapter
- gRPC plugin API (defer until CR-watch is insufficient)

---

## Suggested `dpu-operator` changes

| Change | Risk to Intel/Marvell | Size |
|---|---|---|
| Add `VendorProvider` CRD + get/list/watch RBAC | None if unused | S |
| `requiresProvider` map; gate **only** when true | None (`false` for intel/marvell) | S |
| Condition `VendorProviderAvailable` on config | Not written for Path A | S |
| Document condition writer table (`Ready` reserved) | Docs / soft enforce | S |
| Optional NVIDIA profile deploys companion image | Default profile unchanged | M |
| **Do not** change Intel/Marvell daemon or VSP reconcile | Explicit non-change | — |

**Isolation guarantee:** Path A never queries `VendorProvider`. No new required
fields on `DpuOperatorConfig` for Intel/Marvell. Existing e2e for those vendors
should pass without any companion deployed.

---

## Phased rollout

| Phase | What | Who |
|---|---|---|
| 0 | Agree SPI text + table + `Ready` reserved | TSC |
| 1 | CRD + nvidia-only gate + docs | `dpu-operator` |
| 2 | Publish `VendorProvider/nvidia` | companion |
| 3 | Optional one-shot NVIDIA install profile | packaging |

---

## Asks of TSC

1. Approve `VendorProvider` as the discovery SPI for out-of-tree vendors.
2. Approve `requiresProvider=false` for Intel and Marvell (**no behavior change**).
3. Approve condition writer rules: `Ready` stays daemon-owned.
4. Confirm NVIDIA-class vendors stay out-of-tree; core does not absorb DPF.

---

## Reference

Lab companion: `opi-nvidia-dpf-adapter` — Create → DPF Ready → OPERATIONAL on
BF-3 without owning OPI or DPF CRDs. Hybrid design:
`docs/hybrid-integration-design.md`.
