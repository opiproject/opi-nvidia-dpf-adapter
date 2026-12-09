# Public readiness checklist (plain language)

Assume **dpu-operator patches are merged**.

| # | Goal | What to do | Status |
|---|---|---|---|
| 1 | OPI HBN/SFC path | `VERIFY_ONLY=1 make verify-sfc-legacy` → PASS | **Done** |
| 2 | Automatic `br-sfc` flows + VF↔SF ping | `make verify-host-dpu-ping` → chain Ready, `fail_mode=secure`, ping 10.10.10.2→.1 | **Done** |
| 3 | Lab bridge cleanup | Lab only — not a release task | — |
| 4 | Images | **Use proper version tags** via `make release VERSION=v0.1.0` ([release.md](release.md)); not tags like `:spi-sfc-e2e` | Pending |
| 5 | OPI docs | End-user path: [install.md](install.md); developer path: [developer-workflow.md](developer-workflow.md) | **Done** (R1) |
| 6 | Support matrix | BF-3 / k3s 1.36 / DPF 26.4 / known limits | Pending |

---

## #2 — how it works (proven)

`br-sfc` with `fail_mode=secure` needs OpenFlow from **sfc-controller**. That
controller only programs ports that appear on a **`DPUServiceChain`** via
**`DPUServiceInterface`** labels. A raw Multus pod (`ping-dpu`) puts an SF on
the bridge but is **not** chainable.

```text
DPUServiceInterface (vf, label vf=pf0vf10)     ← pf0vf10-rep
DPUServiceInterface (service, label app=…)    ← ping-sf-ifc (tied to DPUService)
        │
        ▼
DPUServiceChain (both matchLabels in one switch)   ← vf10-to-ping-sf
        │
        ▼
sfc-controller writes OpenFlow on br-sfc
```

**Lab command:** after `verify-parity`, run
`make sample-push-ping-sf-chart` then `make verify-host-dpu-ping`
([user-guide-milestones.md](user-guide-milestones.md) step 8).

Do **not** add manual `ovs-ofctl … actions=NORMAL` on the happy path. That was
an early Multus-only demo and is obsolete for this checklist.
