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
| **E — OPI dpu-operator off** | Redeploy OPI / try VendorProvider | `DpuOperatorConfig` + `openshift-dpu-operator` ns/controller |

Default for “start Create afresh”: **Level A** (+ wait/clear stuck DPF children).  
Use **D** when you intend to reinstall DPF/Kamaji.  
Use **E** (after **D**, or at least after **A+B**) before redeploying
`feat/vendor-provider-spi` / a new OPI `dpu-operator` build.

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

# 3) Stop Argo from recreating DPF in-cluster-* Deployments, then Helm uninstall
kubectl delete applications.argoproj.io --all -A --ignore-not-found --wait=false 2>/dev/null || true
helm -n dpf-operator-system list
helm -n dpf-operator-system uninstall dpf-operator --ignore-not-found 2>/dev/null || true
# NVIDIA chart keeps CRDs (helm.sh/resource-policy: keep) — expected.

# 3b) Drop NVIDIA DPFOperatorConfig (Helm uninstall does NOT delete it).
# Stale Ready/Success CRs with empty ns block LCM create-if-absent on next M1.
kubectl -n dpf-operator-system delete dpfoperatorconfig --all --ignore-not-found --wait=false
kubectl -n dpf-operator-system patch dpfoperatorconfig dpfoperatorconfig --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true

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
- `DpuOperatorConfig` unless you continue with **Level E**

**Must be gone after Level D:** Helm `dpf-operator` release; controller Deployments;
`DPFOperatorConfig` (otherwise next M1 LCM skips install and leaves an empty ns).

**Never required for Create retry:** deleting CRDs; wiping BF flash / host `/etc`.

---

## Level E — Remove OPI `dpu-operator` (VendorProvider / OPI redeploy)

Needed before you redeploy a new OPI build (e.g. `feat/vendor-provider-spi`)
so the controller and CRDs match the SPI branch. Prefer **Level D** first so
DPF/adapter are already gone; at minimum finish **A** + **B**.

```bash
# Always use --wait=false on Level E. Waiting on finalizers / webhooks hangs
# the shell (seen repeatedly on dh5). Ctrl+C if a prior command is stuck, then
# continue from the next line.

# 1) Drop DpuOperatorConfig (adapter finalizer may stick if B already ran)
kubectl delete dpuoperatorconfig dpu-operator-config --ignore-not-found --wait=false
kubectl patch dpuoperatorconfig dpu-operator-config --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
kubectl get dpuoperatorconfig 2>/dev/null || echo "no DpuOperatorConfig"

# 2) Undeploy OPI controller (do NOT use `task undeploy` — it can hang on ns wait)
kubectl -n openshift-dpu-operator delete deploy,ds,sts,svc,cm,secret,sa,role,rolebinding \
  --all --ignore-not-found --wait=false
kubectl delete clusterrole,clusterrolebinding -l app.kubernetes.io/name=dpu-operator \
  --ignore-not-found --wait=false 2>/dev/null || true
kubectl delete validatingwebhookconfiguration,mutatingwebhookconfiguration \
  -l app.kubernetes.io/name=dpu-operator --ignore-not-found --wait=false 2>/dev/null || true
kubectl delete validatingwebhookconfiguration dpu-operator-validating-webhook-configuration \
  --ignore-not-found --wait=false
kubectl delete mutatingwebhookconfiguration network-resources-injector-webhook \
  --ignore-not-found --wait=false 2>/dev/null || true
kubectl delete ns openshift-dpu-operator --ignore-not-found --wait=false

# If ns stuck Terminating (common on dh5): merge-patch on spec.finalizers is a
# no-op for the "kubernetes" finalizer — use the finalize subresource instead.
kubectl get ns openshift-dpu-operator -o jsonpath='{.status.phase}{" finalizers="}{.spec.finalizers}{"\n"}' 2>/dev/null || true
kubectl -n openshift-dpu-operator delete all,cm,secret,sa,role,rolebinding,pvc \
  --all --ignore-not-found --wait=false --force --grace-period=0 2>/dev/null || true
# Clear any leftover CRs in that ns (finalizers first if needed)
kubectl api-resources --verbs=list --namespaced -o name 2>/dev/null | while read -r r; do
  kubectl -n openshift-dpu-operator get "$r" -o name 2>/dev/null
done
# Finalize API (required when phase=Terminating and finalizers=["kubernetes"])
kubectl get ns openshift-dpu-operator -o json \
  | sed 's/"kubernetes"//' \
  | kubectl replace --raw /api/v1/namespaces/openshift-dpu-operator/finalize -f - 2>/dev/null \
  || kubectl get ns openshift-dpu-operator -o json \
       | python3 -c 'import sys,json; o=json.load(sys.stdin); o["spec"]["finalizers"]=[]; json.dump(o,sys.stdout)' \
       | kubectl replace --raw /api/v1/namespaces/openshift-dpu-operator/finalize -f -

# 3) Drop VendorProvider CRs (cluster-scoped; survive ns delete)
kubectl delete vendorprovider --all --ignore-not-found --wait=false
kubectl patch vendorprovider nvidia --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
kubectl delete vendorprovider nvidia --ignore-not-found --wait=false

# 4) Confirm controller + config gone
kubectl get ns openshift-dpu-operator 2>/dev/null || echo "openshift-dpu-operator ns gone"
kubectl get deploy -A | grep -i dpu-operator || echo "no dpu-operator deploy"
kubectl get dpuoperatorconfig,vendorprovider 2>/dev/null || echo "no OPI config CRs"
```

### Optional — refresh OPI CRDs (SPI / API change)

Only if you need the new `VendorProvider` CRD (or other API) from the branch
you are about to deploy. Do **not** delete DPF CRDs here.

```bash
cd ~/dpu-operator
# After undeploy, reinstall CRDs from the SPI branch, then deploy:
task deploy-upstream-certmanager
# or: make install && make deploy KUBECTL=kubectl   # match your lab profile
kubectl get crd vendorproviders.config.openshift.io
kubectl -n openshift-dpu-operator get deploy,pods
```

Then redeploy the adapter (`make deploy`) so it can publish
`VendorProvider/nvidia`, and continue M1 from `DpuOperatorConfig` + vendor.

---

## What you should see after each level (sanity)

| After | Expect |
|---|---|
| A | No OPI DPU; no DPF `dpu`/`bfb` (or briefly `Deleting` then gone) |
| B | No `opi-nvidia-dpf-adapter-system` pods |
| C | No `lifecycle.opi.nvidia.com/vendor` annotation |
| D | No `dpf-operator` Helm release; `dpf-operator-system` pods empty; Kamaji chart gone if uninstalled |
| E | No `openshift-dpu-operator` ns; no `DpuOperatorConfig` / `VendorProvider`; (optional) new OPI CRDs after reinstall |

```bash
kubectl get dataprocessingunit,servicefunctionchain -A
kubectl -n dpf-operator-system get dpu,dpucluster,pods
helm -n dpf-operator-system list
kubectl get ns opi-nvidia-dpf-adapter-system 2>/dev/null || echo "adapter ns gone"
kubectl get ns openshift-dpu-operator 2>/dev/null || echo "dpu-operator ns gone"
kubectl get dpuoperatorconfig 2>/dev/null || echo "no DpuOperatorConfig"
```

Then M1/M3 bring-up again as needed (OPI deploy → adapter → LCM).

---

## Related

| Doc | Role |
|---|---|
| [hybrid-integration-design.md](hybrid-integration-design.md) | Normative uninstall policy |
| [lab/user-guide-milestone-03-create.md](lab/user-guide-milestone-03-create.md) | Create + static→Kamaji cutover (historical) |
| [lab/user-guide-milestone-01-dpf-bringup.md](lab/user-guide-milestone-01-dpf-bringup.md) | Redeploy adapter / LCM (historical) |
| [lcm-helm-client.md](lcm-helm-client.md) | Adopt / retain vs delete-owned |
