# User guide — Milestone 1: `dpf-operator` bring-up via OPI

Minimal host-cluster path to install NVIDIA **`dpf-operator` v26.4.0** through
the OPI LCM adapter (no manual `helm install dpf-operator`).

Validated on single-node k3s with BlueField-**3**. Condensed procedure; full
lab checklist is `working-directory/GOAL-01-deploy-dpf-operator.md` (P0–P4, T2–T5).

---

## Pass criteria

| Check | Want |
|---|---|
| `dpf-operator-controller-manager` | Available |
| `dpf-provisioning-controller-manager` + `dpuservice-controller-manager` | Available |
| OPI `DpuOperatorConfig` | `VendorOperatorSupported=True`, `VendorOperatorReady=True` |
| `VendorDPUReady` | `True` when a live DPF `DPU` is phase=`Ready` (may stay `Unknown` until Create + OOB/`br-dpu` + optional SLR) |
| Adapter managers | Running on `:your-tag` |
| Hardware VSP | `1/1`, container=`vsp` only (not mock `2/2`) |
| NFD rule | `NodeFeatureRule/opi-nvidia-bluefield-profile` present |

OPI condition `Ready=False` / `FinalizerAdded` is **expected** on a host-only
bring-up (daemon-owned). Ignore stuck `kamaji-etcd-defrag-job` when kamaji is
disabled. DPU-side Kubernetes is **out of scope**.

---

## Prerequisites

### (a) Software (CLI)

| Tool | Requirement |
|---|---|
| `kubectl` | Reaches host API |
| `helm` | **v3.5+** |
| `go` | **1.26.x** to build |
| Docker / buildah / podman | Image build/push |
| MFT (`mst`, `mlxfwreset`) | Host SLR when DPF asks for SystemLevelReset |

### (b) Cluster apps

| App | Requirement |
|---|---|
| Kubernetes | Adapter pin: minor **v1.36.x** (e.g. k3s 1.36.4) |
| cert-manager | NS `cert-manager`; pods Running |
| Argo CD | NS **`argocd`**; CRD `applications.argoproj.io` |
| Node Feature Discovery | Chart installed; CRD `nodefeaturerules.nfd.k8s-sigs.io` (DPF Helm + lab VSP label) |
| Clean slate | No conflicting `dpf-operator` Helm release / leftover adapter NS |

```bash
kubectl get crd applications.argoproj.io certificates.cert-manager.io \
  nodefeaturerules.nfd.k8s-sigs.io
kubectl get pods -n argocd -n cert-manager -n node-feature-discovery
```

### (c) Host / BlueField

| Check | Want |
|---|---|
| BlueField-**3** PCI (`lspci -nn \| grep 15b3`) | Present (DPF 26.4 Create profile) |
| `mlx5` / DOCA or OFED host stack | Usable |
| `sudo mst start` + `/dev/mst/*pciconf0` | Works when you need SLR |
| Egress | NGC Helm + container registries |

**Host OOB bridge (for `VendorDPUReady` / DPU leave Initializing):** DPF expects
Linux bridge **`br-dpu`** (default) with an OOB uplink on the management
network — see [DPF host network prerequisites](https://networking-docs.nvidia.com/dpf/26.4.1/host-network-configuration-prerequisites).
DPF does not create the bridge. An empty `br-dpu` clears the name check; a
cabled spare NIC (not your primary SSH interface) should be enslaved before
full provisioning. High-speed PFs (`enp13s0f*`) and `tmfifo_net0` are not the
OOB uplink.

Do **not** `helm install dpf-operator` yourself — LCM does that.

---

## Procedure

Replace `IMG` with your registry/tag (example: `docker.io/<user>/opi-nvidia-dpf-adapter:goal01-fix4`).

### 1) OPI `dpu-operator` (CRDs + controller)

```bash
# From opiproject/dpu-operator (or fork), upstream-certmanager profile:
export KUBECONFIG_HOST=$HOME/.kube/config
# Build/push/deploy per that repo’s Taskfile.
kubectl get crd dpuoperatorconfigs.config.openshift.io
kubectl -n openshift-dpu-operator get deploy,pods
```

Keep OPI CRD bases available:

```bash
kubectl apply -f <path-to-dpu-operator>/config/crd/bases/
```

Install NFD if missing (required for DPF Helm `NodeFeatureRule` and lab VSP labeling):

```bash
helm repo add nfd https://kubernetes-sigs.github.io/node-feature-discovery/charts
helm upgrade --install node-feature-discovery nfd/node-feature-discovery \
  -n node-feature-discovery --create-namespace
```

### 2) Deploy this adapter (lab profile)

`make deploy` defaults to **`DEPLOY_PROFILE=lab`**:

- Hardware VSP (PCI `/sys`, no mock sidecar)
- NFD `NodeFeatureRule` → label `hardware.opiproject.org/profile=nvidia-bluefield` on PCI vendor `15b3`
- Image pin from `IMG` (via `kustomize edit set image`)

Kind/CI: `make deploy-kind` or `DEPLOY_PROFILE=kind`.

```bash
cd <opi-nvidia-dpf-adapter>
export IMG=<registry>/opi-nvidia-dpf-adapter:<tag>

make docker-build docker-push IMG=$IMG
make deploy IMG=$IMG

kubectl -n opi-nvidia-dpf-adapter-system rollout status \
  deploy/opi-nvidia-dpf-adapter-controller-manager
kubectl -n opi-nvidia-dpf-adapter-system get deploy \
  opi-nvidia-dpf-adapter-controller-manager \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
# must match $IMG

kubectl get nodefeaturerule opi-nvidia-bluefield-profile
kubectl -n opi-nvidia-dpf-adapter-system get pods \
  -l app.kubernetes.io/component=vsp -o wide
# Want: 1/1, containers=vsp only
```

### 3) Enable LCM → Helm-install `dpf-operator`

```bash
kubectl apply -f - <<'EOF'
apiVersion: config.openshift.io/v1
kind: DpuOperatorConfig
metadata:
  name: dpu-operator-config
  annotations:
    lifecycle.opi.nvidia.com/vendor: nvidia
    lifecycle.opi.nvidia.com/vendor-operator-version: v26.4.0
spec: {}
EOF
```

```bash
kubectl -n dpf-operator-system get deploy,pods
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
# Want: VendorOperatorSupported=True
# VendorOperatorReady → True after step 4 siblings are Available
```

**Do not** `helm install` `dpf-operator` yourself.

### 4) NVIDIA `DPFOperatorConfig` (siblings) — automatic

After Helm succeeds, **LCM creates** `dpf-operator-system/dpfoperatorconfig`
when absent (lab defaults: `argoCDNamespace=argocd`, `installViaHostAgent`,
kamaji/static disabled). Live objects are **not** overwritten.

```bash
kubectl -n dpf-operator-system get dpfoperatorconfig
kubectl rollout status -n dpf-operator-system \
  deploy/dpf-provisioning-controller-manager \
  deploy/dpuservice-controller-manager --timeout=300s
# Also expect hostagent pod (e.g. <node>-dms) and bfb-registry
```

**PASS:** siblings Available + `VendorOperatorReady=True`.  
Do **not** block on NVIDIA `DPFOperatorConfig` phase Pending / DPUServices “not ready”.

Break-glass only (missing / stuck terminating):

```bash
kubectl -n dpf-operator-system patch dpfoperatorconfig dpfoperatorconfig \
  --type=merge -p '{"metadata":{"finalizers":[]}}'
kubectl apply -f config/samples/dpfoperatorconfig-lab.yaml
```

### 5) Hardware VSP — verify (already from step 2)

```bash
kubectl get node --show-labels | tr ',' '\n' | grep hardware.opiproject || true
kubectl -n opi-nvidia-dpf-adapter-system get pod -l app.kubernetes.io/component=vsp \
  -o jsonpath='{range .items[*]}{.metadata.name}{" containers="}{.spec.containers[*].name}{" image="}{.spec.containers[0].image}{"\n"}{end}'
```

### 6) `VendorDPUReady` (Create path + host networking + optional SLR)

`VendorDPUReady=True` requires a live DPF `DPU` with **phase=Ready**. That
usually means:

1. Host `br-dpu` exists (and ideally has a cabled OOB member + IP).
2. OPI Create of a BF-3 `DataProcessingUnit` (Milestone 2/3 / Goal-02–03) so
   DPF children appear.
3. If DPF reports `Rebooting` / `SystemLevelReset`, run host SLR — the adapter
   **never** runs `mlxfwreset`.

```bash
# Bridge (lab): create empty first if needed; add spare NIC when cabled
ip link add name br-dpu type bridge 2>/dev/null || true
ip link set br-dpu up

# After DPU exists and if rebootMethod=SystemLevelReset:
sudo mst start
sudo mlxfwreset -d /dev/mst/<bf-device> -y -l 4 --sync 0 r
```

```bash
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\t"}{.message}{"\n"}{end}'
```

Deferring `VendorDPUReady` is allowed for Milestone 1 if Helm/LCM + VSP are
proven and you call out the deferral.

---

## Final verify

```bash
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
kubectl get deploy,pods -n dpf-operator-system
kubectl get pods -n opi-nvidia-dpf-adapter-system
kubectl get nodefeaturerule opi-nvidia-bluefield-profile
```

---

## Minimal command map

| Step | Action |
|---|---|
| 1 | OPI `dpu-operator` + NFD |
| 2 | `make deploy` (lab: hardware VSP + NFD label rule) |
| 3 | OPI `DpuOperatorConfig` annotations → LCM Helm-installs DPF |
| 4 | LCM creates NVIDIA `DPFOperatorConfig` → siblings + `VendorOperatorReady` |
| 5 | Verify VSP `1/1` / `vsp` only |
| 6 | `br-dpu` + Create/SLR as needed → `VendorDPUReady` |

---

## Related docs

| Doc | Role |
|---|---|
| [user-guide-milestone-02-observe.md](user-guide-milestone-02-observe.md) | Observe / Read before Create |
| [hybrid-integration-design.md](hybrid-integration-design.md) | Implementation contract |
| [lcm-ensure-installed.md](lcm-ensure-installed.md) | EnsureInstalled flow |
| [lcm-preflight-deps.md](lcm-preflight-deps.md) | cert-manager / Argo / k8s gates |
| [lcm-version-pin.md](lcm-version-pin.md) | Chart pin `v26.4.0` |
| [vsp.md](vsp.md) | VSP / BlueField details |
