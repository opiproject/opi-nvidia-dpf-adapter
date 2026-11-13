# OPI TSC proposal — Minimal VendorProvider SPI (v0)

**Status:** Draft for discussion  
**Companion context:** `opi-nvidia-dpf-adapter` stays out-of-tree (separate binary/repo)  
**Hard constraint:** Intel and Marvell operations must not change

---

## One sentence

If `DpuOperatorConfig` selects a vendor that **requires** an external provider,
OPI ensures that provider is installed by **agreed convention**, a
`VendorProvider` for that vendor becomes **Available**, and that provider owns
lifecycle + translation and must **not** write `Ready`. Intel and Marvell set
`requiresProvider=false` and keep today’s in-tree VSP/daemon path.

---

## Problem

- Intel / Marvell are handled **inside** `dpu-operator` (daemon + VSP).
- NVIDIA needs a **separate control plane** (DPF) plus CR translation.
- Merging the NVIDIA **adapter codebase** into `dpu-operator` is undesirable.
- Users should still apply **only OPI CRs** (transparent UX).

Today the companion works by watching the same CRs. What is missing is a
**documented handshake** (discovery + status ownership) **and** an OPI-owned
convention for **when/how the companion itself is installed** — without
affecting Path A vendors or stuffing DPF into core.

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
   daemon + in-tree VSP            1) ensure companion Deployment
            |                         (OPI convention / image pin)
   device / CNI / SFC pods         2) discover VendorProvider
                                   3) companion: LCM + translate + VSP
                                      → DPF (still out-of-tree)
```

| | Path A Intel/Marvell | Path B NVIDIA |
|---|---|---|
| `VendorProvider` required? | **No** | **Yes** |
| Who installs the **adapter**? | N/A | **OPI convention** (core/chart/profile) |
| Who installs/adopts **DPF**? | N/A | Companion |
| Who writes `Ready`? | Daemon (today) | Daemon (today) |
| Who writes vendor conditions? | N/A | Companion |
| User API change? | **None** | Still OPI CRs only |

### Important split

| Layer | May know | Must not know |
|---|---|---|
| `dpu-operator` / OPI packaging | Companion image (or chart), version pin, RBAC, deploy when `vendor=nvidia` | DPF Helm charts, Kamaji, Multus, FieldMapping |
| Companion (`opi-nvidia-dpf-adapter`) | DPF adopt/install, translate, VSP | — |
| SPI (`VendorProvider`) | Provider Available after companion is up | How DPF works |

The companion is an **OPI-owned** adapter. Agreeing on its install convention is
in scope. Absorbing **DPF** into core is not.

---

## Control flow

### Intel / Marvell (no change)

1. Apply `DpuOperatorConfig` (as today).
2. Core starts daemon / VSP — **no** companion deploy, **no** `VendorProvider` lookup.
3. Existing node labels, DPU objects, SFC → pod path unchanged.
4. `Ready` remains daemon-owned.

### NVIDIA (transparent additive path)

1. User enables NVIDIA on `DpuOperatorConfig` (existing enablement / profile).
2. **OPI convention:** `dpu-operator` (or its install chart) ensures the
   companion Deployment exists from a pinned image / config
   (e.g. `OPI_NVIDIA_ADAPTER_IMAGE`, chart value, or OLM operand).
3. Companion becomes Ready and creates `VendorProvider/nvidia` with
   `Available=True`.
4. Core gates: provider Available? If not → `VendorProviderAvailable=False`
   (“provider missing / still installing”).
5. Companion: EnsureInstalled DPF, translate children, write
   `VendorOperator*` / `DPFReady` only — never `Ready`.

No second user API: enabling NVIDIA implies adapter install via convention.

---

## Adapter install convention (OPI-owned)

Proposed defaults (exact knobs are an implementation detail for Phase 1–2):

| Knob | Intent |
|---|---|
| Trigger | `DpuOperatorConfig` selects `vendor=nvidia` (or equivalent profile) |
| What is deployed | Deployment (+ RBAC) for `opi-nvidia-dpf-adapter` |
| Image source | Pinned OPI-published image or chart value |
| Namespace | Agreed (e.g. same as dpu-operator or dedicated ns) |
| Intel/Marvell | Trigger never fires (`requiresProvider=false`) |

Failure modes stay clear:

- Companion not scheduled → `VendorProvider` absent → core reports provider not Available.
- Companion up, DPF missing → companion’s own `VendorOperatorSupported=Blocked` (existing LCM).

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
| `intel` | `false` | Never deploy companion; never look up `VendorProvider` |
| `marvell` | `false` | Same |
| `nvidia` | `true` | Ensure companion (convention) + require `VendorProvider` Available |
| Other vendor companions | out of scope | Implement the same pattern in their own repositories |

### 3. Condition writer rules (shared schema)

| Condition | Writer | Rule |
|---|---|---|
| `Ready` | Daemon | Providers **must not** write |
| `VendorProviderAvailable` | Core | Only for `requiresProvider` vendors |
| `VendorOperatorSupported` / `VendorOperatorReady` | Provider | Lifecycle (incl. DPF) |
| Vendor-scoped e.g. `DPFReady` | Provider | Translation |

### Explicitly out of v0

- DPF Helm/OLM **client** and version policy inside `dpu-operator`
- FieldMapping engine in core
- Merging the adapter **codebase** into `dpu-operator` (binary stays separate)
- gRPC plugin API (defer until CR-watch is insufficient)

**In scope for v0 / early phases:** OPI convention to **deploy the companion
binary** when NVIDIA is enabled.

---

## Suggested `dpu-operator` changes

| Change | Risk to Intel/Marvell | Size |
|---|---|---|
| Add `VendorProvider` CRD + get/list/watch RBAC | None if unused | S |
| `requiresProvider` map; gate **only** when true | None (`false` for intel/marvell) | S |
| Ensure companion Deployment when `vendor=nvidia` (image/RBAC pin) | Branch never runs for Path A | M |
| Condition `VendorProviderAvailable` on config | Not written for Path A | S |
| Document condition writer table (`Ready` reserved) | Docs / soft enforce | S |
| **Do not** change Intel/Marvell daemon or VSP reconcile | Explicit non-change | — |
| **Do not** embed DPF charts or translate engine | Keeps core neutral | — |

**Isolation guarantee:** Path A never queries `VendorProvider` and never
deploys the NVIDIA companion. No new required fields on `DpuOperatorConfig`
for Intel/Marvell. Existing e2e for those vendors should pass without any
companion deployed.

---

## Phased rollout

| Phase | What | Who |
|---|---|---|
| 0 | Agree SPI text + `requiresProvider` table + `Ready` reserved + **adapter install convention** | TSC |
| 1 | CRD + nvidia-only gate + docs | `dpu-operator` |
| 2 | Core/chart ensures companion Deployment from pinned image; companion publishes `VendorProvider/nvidia` | `dpu-operator` + companion |
| 3 | Harden pins, upgrade story, multi-arch; still no DPF in core | OPI packaging |

---

## Asks of TSC

1. Approve `VendorProvider` as the discovery SPI for out-of-tree providers.
2. Approve `requiresProvider=false` for Intel and Marvell (**no behavior change**).
3. Approve condition writer rules: `Ready` stays daemon-owned.
4. Approve that **OPI owns installing the NVIDIA companion** by convention when
   NVIDIA is enabled (image/chart pin) — separate from absorbing DPF into core.
5. Confirm DPF lifecycle/translation stay in the companion binary, not in
   `dpu-operator` main.

---

## Implementation status

- Companion registers `VendorProvider/nvidia` via
  `pkg/lifecycle.EnsureVendorProviderNVIDIA` (this repo).
- Core CRD / gate / companion Deployment: `dpu-operator` branch
  `feat/vendor-provider-spi` (see `doc/vendor-provider-spi.md` there).

## Reference

Lab companion: `opi-nvidia-dpf-adapter` — Create → DPF Ready → OPERATIONAL on
BF-3 without owning OPI or DPF CRDs. Hybrid design:
`docs/hybrid-integration-design.md`.
