# Public readiness checklist (plain language)

Assume **dpu-operator patches are merged**.

| # | Goal | What to do | Status |
|---|---|---|---|
| 1 | OPI HBN/SFC path | `VERIFY_ONLY=1 make lab-verify-sfc` → PASS | **Done** |
| 2 | Automatic `br-sfc` flows (no manual `NORMAL`) | **Proven:** `vf10-to-hbn` Ready + flows under `fail_mode=secure`. Optional later: same pattern for a ping **DPUService** (not raw Multus `ping-dpu`) | **Mechanism done**; full ping-via-chain optional |
| 3 | Lab bridge cleanup | Lab only — not a release task | — |
| 4 | Images | **Use proper version tags** (e.g. `:v0.1.0`), not lab tags like `:spi-sfc-e2e` | Pending |
| 5 | OPI docs | How to enable NVIDIA + which image tag | Pending |
| 6 | Support matrix | BF-3 / k3s 1.36 / DPF 26.4 / known limits | Pending |

---

## #2 explained simply

**Symptom:** `pf0vf10` and the SF are **on** `br-sfc`, but with `fail_mode=secure` the flow table is empty → packets drop. Lab fixed it with hand-added `NORMAL`.

**Wanted:** DPF’s **sfc-controller** adds the flows for you.

**How DPF does that:** a **`DPUServiceChain`** lists two interfaces by **labels**. Those labels must sit on **`DPUServiceInterface`** objects. For an SF, the type is **`service`**, and that SF must belong to a **`DPUService`** — **not** a raw Multus pod (`ping-dpu`).

```text
DPUServiceInterface (vf, label vf=pf0vf10)     ← you have: pf0vf10-rep
DPUServiceInterface (service, label …)       ← must be a DPUService’s SF
        │
        ▼
DPUServiceChain (both matchLabels in one switch)
        │
        ▼
sfc-controller writes OpenFlow on br-sfc
```

**First experiment (no new DPUService):** chain VF10 → existing HBN:

```bash
kubectl apply -f config/samples/lab-vf-sf-ping/05-vf-interface.yaml
kubectl apply -f config/samples/lab-vf-sf-ping/06-vf-to-hbn-chain.yaml
kubectl get dpuservicechain vf10-to-hbn -n default
# on DPU: sudo ovs-ofctl dump-flows br-sfc
```

**Full ping without NORMAL:** replace raw `ping-dpu` with a small **`DPUService`** + `DPUServiceInterface` (`interfaceType: service`, NAD `default/mybrsfc-lab`), then a chain `vf=pf0vf10` ↔ that service label. Until then, Multus `ping-dpu` + manual `NORMAL` stays a lab demo only.
