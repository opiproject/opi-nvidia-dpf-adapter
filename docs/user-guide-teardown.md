# User guide — Teardown / clean-up

**Order with milestones:** tear down **after** Create experiments, or
between Create retries. Contract (what the adapter must / must not delete):
[hybrid-integration-design.md](hybrid-integration-design.md) § Uninstall policy.

This guide is **lab ops**. Prefer the smallest level that matches your goal.

---

## Levels (pick one)

| Level | Goal | Touches DPF Helm / CRDs? |
|---|---|---|
| **A — OPI workload only** | Re-run Create (new DPU / SFC) | No — children GC with OPI delete |
| **B — Adapter off cluster** | Remove companion Deployments | No |
| **C — Stop NVIDIA claim** | LCM stops managing NVIDIA | No (DPF stays) |
| **D — Lab reset (destructive)** | Wipe DPF / Kamaji / tenant | **Yes — operator decision** |

Default for “start Create afresh”: **Level A**. Do **not** jump to D unless you intend a full reinstall.

---

## Level A — Delete OPI workload (safe Create retry)

Delete **owners first**. Same-namespace DPF children GC via ownerRef;
cross-namespace children use the cleanup finalizer.

```bash
# Optional SFC
kubectl delete servicefunctionchain hbn-lab-chain -n default --ignore-not-found

# OPI DPU (BF-3 lab name)
kubectl delete dataprocessingunit dh5-bluefield-3 --ignore-not-found

# Wait until DPF children for that DPU are gone
kubectl -n dpf-operator-system get dpu,dpuflavor,bfb,dpudevice 2>/dev/null
```

**Kamaji / static cluster cutover** (keep DPF, swap cluster type):

1. Delete OPI `DataProcessingUnit` first (above).
2. Delete static `DPUCluster` + its kubeconfig secret (if present).
3. Apply `config/samples/dpucluster-kamaji-lab.yaml` (or reverse).
4. Re-apply flavor + BF-3 sample — see [M3](user-guide-milestone-03-create.md).

**Do not:** `kubectl delete crd` for OPI or `*.dpu.nvidia.com`;
`helm uninstall` DPF “to clean up a DPU”.

---

## Level B — Undeploy the adapter

Removes translator + VSP (+ lab overlay bits). Leaves OPI/DPF CRDs and
DPF Helm release alone.

```bash
cd ~/opi-nvidia-dpf-adapter
make undeploy
# make uninstall  → no-op here (this repo owns no CRDs)
```

To bring the adapter back: rebuild/push image → `make deploy` (see M1).

---

## Level C — Stop NVIDIA enablement (keep DPF)

```bash
# Prefer clearing vendor on the live object (exact field depends on CRD pin)
kubectl get dpuoperatorconfig dpu-operator-config -o yaml
# Remove / unset spec.vendor nvidia and/or annotation:
#   lifecycle.opi.nvidia.com/vendor
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/vendor- --overwrite
```

LCM stops claiming NVIDIA. **Existing DPF CRs and Helm release stay**
until you delete OPI owners (Level A) or explicitly remove DPF (Level D).

---

## Level D — Destructive lab reset (explicit)

Only when you want a **cluster-level** redo. Adapter will **not** do this
for you.

Typical operator-only sequence (order matters):

```bash
# 1) OPI owners first (Level A)
kubectl delete servicefunctionchain --all -A --ignore-not-found
kubectl delete dataprocessingunit --all --ignore-not-found

# 2) DPUCluster + tenant kubeconfig
kubectl -n dpf-operator-system delete dpucluster --all --ignore-not-found
kubectl -n dpf-operator-system delete secret -l '...' --ignore-not-found
# or named secrets from your samples

# 3) DPF Helm — ONLY if you intend to reinstall DPF
# helm -n dpf-operator-system uninstall dpf-operator   # confirm release name first

# 4) Kamaji (optional)
# helm -n kamaji-system uninstall kamaji

# 5) Adapter
make undeploy
```

**Never required / usually wrong for Create retry:**

- Deleting OPI or DPF **CRDs**
- Wiping host `/etc` or BF flash as “cleanup”
- `removal-policy=delete-owned` unless the release is truly adapter-owned
  and you accept Helm uninstall (see hybrid design)

DPF Helm uninstall via LCM only when ownership is `controller` (or adopted
with delete-owned) **and** annotation
`lifecycle.opi.nvidia.com/removal-policy=delete-owned`. Lab adopt defaults
to **retain**.

---

## Verify clean enough for Create retry

```bash
kubectl get dataprocessingunit,servicefunctionchain -A
kubectl -n dpf-operator-system get dpu,dpucluster
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
make lab-verify-operational-prereqs   # after Multus/Argo/flavor still present
```

Then follow [M3 Create](user-guide-milestone-03-create.md) from the flavor /
DPU apply steps (or M1 if you removed the adapter / DPF).

---

## Related

| Doc | Role |
|---|---|
| [hybrid-integration-design.md](hybrid-integration-design.md) | Normative uninstall policy |
| [user-guide-milestone-03-create.md](user-guide-milestone-03-create.md) | Create + static→Kamaji cutover |
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | Redeploy adapter / LCM |
| [lcm-helm-client.md](lcm-helm-client.md) | Adopt / retain vs delete-owned |
