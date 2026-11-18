# OPI ↔ NVIDIA DPF adapter — overview (for TSC / partners)

Audience already knows **OPI `dpu-operator`** and **NVIDIA `dpf-operator`**.
This document explains the **third** piece: `opi-nvidia-dpf-adapter`.

---

## One sentence

The adapter is a **companion operator** that (1) installs/adopts the pinned
NVIDIA DPF operator via OPI LCM, and (2) translates OPI CRs into NVIDIA DPF
CRs — without forking either upstream.

---

## Where it sits

```
┌─────────────────────┐     ┌──────────────────────────┐     ┌─────────────────────┐
│  OPI dpu-operator   │     │  opi-nvidia-dpf-adapter  │     │  NVIDIA dpf-operator│
│  (OPI APIs, daemon) │────▶│  LCM + FieldMapping + VSP│────▶│  DPF APIs / Helm    │
└─────────────────────┘     └──────────────────────────┘     └─────────────────────┘
        owns OPI CRs              owns neither API                  owns DPF CRs
```

| Component | Owns | Does |
|---|---|---|
| **OPI `dpu-operator`** | `DataProcessingUnit`, `DpuOperatorConfig`, SFC, … | Cluster DPU intent, daemon/VSP handshake surface |
| **NVIDIA `dpf-operator`** | `DPU`, `DPUFlavor`, `BFB`, `DPUCluster`, `DPUService`, … | Provision BF, Kamaji/static clusters, services |
| **This adapter** | **No** OPI/DPF CRDs | Watch OPI → SSA DPF; LCM Helm-install DPF; node VSP stamps hardware |

NVIDIA-specific code lives **here**, not in-tree in
[`opiproject/dpu-operator`](https://github.com/opiproject/dpu-operator)
(hybrid / companion model — see [hybrid-integration-design.md](hybrid-integration-design.md)).

---

## Lifecycle (what runs when)

```
1. Cluster has OPI CRDs (+ optional seed DPF CRDs for watch bootstrap)
2. Deploy adapter (manager + hardware VSP DaemonSet)
3. Apply DpuOperatorConfig vendor=nvidia
      → LCM EnsureInstalled
      → preflight (k8s 1.36, cert-manager, Argo, …)
      → Helm install/adopt dpf-operator v26.4.0
      → create DPFOperatorConfig if absent
4. Host DataProcessingUnit appears (lab: dpu-daemon after NFD rule;
      hand-apply sample only when daemon is not owning the host CR)
      → VSP annotates serial / PCI / product / bfb-url
      → FieldMapping emits DPUDevice + DPUFlavor + BFB + DPU (BF-3 when:)
5. DPF provisions BF → join Kamaji tenant → Ready / OPERATIONAL
6. OPI status: DPFReady / DPFHardwareCompatible (adapter status writers)
```

**Binaries**

| Binary | Role |
|---|---|
| Manager (`cmd/main.go`) | Translator + LCM |
| VSP (`cmd/vsp`) | Node plugin: discover BlueField, annotate DPU |
**Enablement annotations** (on `DpuOperatorConfig`):
`lifecycle.opi.nvidia.com/vendor=nvidia`, optional
`lifecycle.opi.nvidia.com/vendor-operator-version=v26.4.0`.

**Uninstall:** adapter removes Helm release only under documented ownership /
removal-policy rules; it does not delete shared DPF CRDs or peer tenants’
objects ([hybrid-integration-design.md](hybrid-integration-design.md)).

---

## Proven lab path (dh5 BF-3)

**Current entry:** [user-guide-lab-milestones.md](user-guide-lab-milestones.md).

| Step | Result |
|---|---|
| Milestone 1 | Daemon-created host DPU; DPF Ready; Kamaji tenant node Ready |
| Parity | `lab-verify-parity` — default chain, OPI CNI attach, SFC |
| Milestone 2 | Host VF ↔ `ping-sf` DPUService ping under `fail_mode=secure` |

Older Observe/Create write-ups:
[M1](lab/user-guide-milestone-01-dpf-bringup.md) →
[M2](lab/user-guide-milestone-02-observe.md) →
[M3](lab/user-guide-milestone-03-create.md) (historical, under `docs/lab/`).

---

## Integration into OPI `dpu-operator` — when?

| Phase | Intent | Status |
|---|---|---|
| **Now (companion)** | Out-of-tree adapter; OPI stays vendor-neutral | **Current** — shipping/lab |
| **Contract freeze** | Mappings, LCM, status writers, versions.yaml as API | In progress via docs + tests |
| **In-tree / “full” integrate** | Move or vendor selected pieces into `dpu-operator` **only after** OPI maintainers accept vendor hooks (no NVIDIA fork of OPI APIs) | **Not dated** — requires OPI TSC/maintainers decision |

Honest framing for TSC: the adapter is the **integration layer** that keeps
OPI core clean. “Fully integrated” means either (a) OPI gains a stable vendor
plugin/LCM SPI and this repo shrinks to thin mappings, or (b) selected
packages are donated upstream. Neither is claimed done today.

Related OPI gap called out in design: Helm `chart` on OPI objects is still
unmerged ([dpu-operator#8](https://github.com/opiproject/dpu-operator/pull/8),
supersedes #6).

---

## Roadmap — what remains in the adapter

### Done / demonstrated (this lab)

- LCM Helm install/adopt of DPF 26.4 + `DPFOperatorConfig` create
- FieldMapping Create path BF-3 → DPF Ready
- VSP hardware identity + status (`DPFReady`, `DPFHardwareCompatible`)
- Kamaji lab profile + durable samples (VIP keepalived, OVS-DOCA flavor, Argo namespaces)

### Near-term (stay in adapter)

| Item | Why adapter |
|---|---|
| ~~OPERATIONAL automation~~ | LCM preflight: Multus + Argo `application.namespaces`; `make lab-verify-operational-prereqs`; OVS flavor stamped |
| Kamaji kubelet-config skew (H3) | DPUFlavor `configFiles` install `opi-strip-kubelet-1.35.timer` on the BF (strips 1.35-only fields after join). Break-glass: `make lab-strip-bf-kubelet-config`. Upstream #1084 rejected; keep until NVIDIA Kamaji/BFB removes the skew. Already-flashed cards need a new flavor + reflash to pick up H3 |
| ServiceFunctionChain → DPUService | Mapping + Kind/conformance done; **dh5 lab PASS** (`lab-verify-sfc` — OPI `DPFReady=True`, HBN children Ready) |
| Other vendor paths | Out of scope; use a separate vendor companion |
| Version bumps | Track DPF window `[26.4, 27)` and k8s 1.36 pin |
| VendorProvider SPI (Phase 1–2) | Companion registers `VendorProvider/nvidia`; core PR on `dpu-operator` `feat/vendor-provider-spi` — see [tsc-vendor-provider-spi-proposal.md](tsc-vendor-provider-spi-proposal.md) |

### Later / upstream-shaped

| Item | Likely home |
|---|---|
| Shared condition schema / Ready semantics | OPI API |
| Drop companion binary if SPI absorbs LCM+translate | After SPI lands |

### Explicit non-goals (adapter does not)

- Own OPI or DPF CRDs
- Run `mlxfwreset` / host SLR (operator/MFT)
- Replace NVIDIA provisioning controllers
- Invent Multus/NAD OPI APIs

---

## Sound bites

1. **“OPI stays vendor-neutral; NVIDIA specifics live in the adapter.”**
2. **“LCM installs DPF; FieldMapping creates DPF children; VSP tells the truth about the card.”**
3. **“We proved Create → Ready → OPERATIONAL on BF-3 with Kamaji in lab.”**
4. **“Full in-tree merge waits on an OPI vendor SPI — not a silent fork.”**
