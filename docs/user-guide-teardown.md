# User guide — Teardown / clean-up

**Order with milestones:** tear down **after** Create experiments, or
between Create retries. Contract (what the adapter must / must not delete):
[hybrid-integration-design.md](hybrid-integration-design.md) § Uninstall policy.

This guide is **lab ops**. Prefer the smallest level that matches your goal.

**Important:** Teardown is **not** “one command empties the cluster.” Each
level removes a different slice. Helm often **keeps CRDs**; DPF objects can
stick in `Deleting` until finalizers are cleared.

---

## Levels (pick one)

| Level | Goal | What actually goes away |
|---|---|---|
| **A — OPI workload** | Re-run Create | OPI DPU/SFC; DPF children **should** GC (may stick in `Deleting`) |
| **B — Adapter off** | Remove companion | Adapter ns/Deploy/RBAC only — **not** DPF |
| **C — Stop NVIDIA claim** | LCM idle | Annotation/vendor cleared — **DPF stays** |
| **D — Lab reset** | Reinstall DPF path | Helm releases + leftover Deployments; CRDs often **remain** |

Default for “start Create afresh”: **Level A** (+ wait/clear stuck DPF children).  
Use **D** only when you intend to reinstall DPF/Kamaji.

---

## Level A — Delete OPI workload (safe Create retry)

```bash
kubectl delete servicefunctionchain hbn-lab-chain -n default --ignore-not-found
kubectl delete dataprocessingunit dh5-bluefield-3 --ignore-not-found

# Expect DPF DPU/BFB to leave; poll:
kubectl -n dpf-operator-system get dpu,bfb,dpudevice,dpuflavor
```

### If DPF objects stick in `Deleting`

Common after the owner is gone or controllers are unhealthy. Strip finalizers
**only** when you accept orphaning that object:

```bash
# Example names from dh5 lab
kubectl -n dpf-operator-system patch dpu dh5-bluefield-3 --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]'
kubectl -n dpf-operator-system patch bfb bf-bundle --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]'

# Confirm gone
kubectl -n dpf-operator-system get dpu,bfb
```

**Do not:** `helm uninstall` DPF just to clear one DPU; delete OPI/DPF CRDs.

---

## Level B — Undeploy the adapter

```bash
cd ~/opi-nvidia-dpf-adapter
make undeploy ignore-not-found=true
```

Success looks like deleted Deployment/DaemonSet/RBAC under
`opi-nvidia-dpf-adapter-system`. **DPF pods in `dpf-operator-system` stay** —
that is expected.

Second `make undeploy` with default `ignore-not-found=false` prints NotFound
noise; use `ignore-not-found=true`.

---

## Level C — Stop NVIDIA enablement (keep DPF)

```bash
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/vendor- \
  lifecycle.opi.nvidia.com/vendor-operator-version- \
  --overwrite

# Confirm annotations are gone
kubectl get dpuoperatorconfig dpu-operator-config -o yaml | grep lifecycle.opi || echo "NVIDIA annotations cleared"
```

Without the adapter running, conditions on this object may go stale — that is
OK. DPF Helm/CRDs are untouched.

---

## Level D — Destructive lab reset (explicit)

Order matters. Adapter does **not** helm-uninstall DPF for you.

```bash
# 1) OPI owners + clear stuck DPF children (Level A + finalizer patch if needed)
kubectl delete servicefunctionchain --all -A --ignore-not-found
kubectl delete dataprocessingunit --all --ignore-not-found
# patch finalizers on any DPU/BFB still Deleting (see Level A)

# 2) DPUCluster + kubeconfig secret (lab sample name)
kubectl -n dpf-operator-system delete dpucluster --all --ignore-not-found
kubectl -n dpf-operator-system delete secret dpu-cluster-1-admin-kubeconfig --ignore-not-found

# 3) DPF Helm release (confirm name first)
helm -n dpf-operator-system list
helm -n dpf-operator-system uninstall dpf-operator
# NVIDIA chart keeps CRDs (helm.sh/resource-policy: keep) — expected.

# 4) Leftover controllers after uninstall (Helm may leave Deployments)
kubectl -n dpf-operator-system delete deploy,sts,ds --all --ignore-not-found
kubectl -n dpf-operator-system get pods   # want empty / only Completed jobs

# 5) Kamaji chart (optional; DPF kamaji-cm lives in dpf-operator-system)
helm -n kamaji-system uninstall kamaji --ignore-not-found 2>/dev/null || true
kubectl -n kamaji-system delete deploy,sts --all --ignore-not-found

# 6) Adapter (if still present)
cd ~/opi-nvidia-dpf-adapter
make undeploy ignore-not-found=true
```

**Still present after a good Level D (normal):**

- DPF / OPI **CRDs** (Helm keep policy)
- cert-manager, Argo, NFD, Multus, `openshift-dpu-operator` (host OPI operator)
- `DpuOperatorConfig` unless you delete it yourself

To drop `DpuOperatorConfig` (optional):

```bash
# May stick on finalizers if adapter was already undeployed — patch if needed
kubectl delete dpuoperatorconfig dpu-operator-config --ignore-not-found
kubectl patch dpuoperatorconfig dpu-operator-config --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
```

**Never required for Create retry:** deleting CRDs; wiping BF flash / host `/etc`.

---

## What you should see after each level (sanity)

| After | Expect |
|---|---|
| A | No OPI DPU; no DPF `dpu`/`bfb` (or briefly `Deleting` then gone) |
| B | No `opi-nvidia-dpf-adapter-system` pods |
| C | No `lifecycle.opi.nvidia.com/vendor` annotation |
| D | No `dpf-operator` Helm release; `dpf-operator-system` pods empty; Kamaji chart gone if uninstalled |

```bash
kubectl get dataprocessingunit,servicefunctionchain -A
kubectl -n dpf-operator-system get dpu,dpucluster,pods
helm -n dpf-operator-system list
kubectl get ns opi-nvidia-dpf-adapter-system 2>/dev/null || echo "adapter ns gone"
```

Then M1/M3 bring-up again as needed.

---

## Related

| Doc | Role |
|---|---|
| [hybrid-integration-design.md](hybrid-integration-design.md) | Normative uninstall policy |
| [user-guide-milestone-03-create.md](user-guide-milestone-03-create.md) | Create + static→Kamaji cutover |
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | Redeploy adapter / LCM |
| [lcm-helm-client.md](lcm-helm-client.md) | Adopt / retain vs delete-owned |
