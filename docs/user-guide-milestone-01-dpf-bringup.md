# User guide — Milestone 1: `dpf-operator` bring-up via OPI

Minimal host-cluster path to install NVIDIA **`dpf-operator` v26.4.0** through
the OPI LCM adapter (no manual `helm install dpf-operator`).

Validated on single-node k3s with BlueField-**3**. Full lab log:
`working-directory/GOAL-01-deploy-dpf-operator.md`.

---

## Pass criteria

| Check | Want |
|---|---|
| `dpf-operator-controller-manager` | Available |
| `dpf-provisioning-controller-manager` + `dpuservice-controller-manager` | Available |
| OPI `DpuOperatorConfig` | `VendorOperatorSupported=True`, `VendorOperatorReady=True` |
| NVIDIA `DPFOperatorConfig` | Present (LCM-created); siblings Available |
| `VendorDPUReady` | `True` when a live DPF `DPU` is phase=`Ready` (may stay `Unknown` until Create + OOB/`br-dpu` + optional SLR) |
| Adapter managers | Running on your `$IMG` tag |
| Hardware VSP | `1/1`, container=`vsp` only (not mock `2/2`) |
| NFD rule | `NodeFeatureRule/opi-nvidia-bluefield-profile` present |

OPI `Ready=False` / `FinalizerAdded` is **expected** on host-only bring-up
(daemon-owned). Ignore stuck `kamaji-etcd-defrag-job` when kamaji is disabled.
DPU-side Kubernetes is **out of scope**.

---

## Prerequisites

Do these **before** `make deploy` / LCM enablement. LCM **checks** cert-manager
and Argo; it does **not** install them. Same for NFD chart and host networking.

### (a) Software (CLI)

| Tool | Requirement |
|---|---|
| `kubectl` | Reaches host API |
| `helm` | **v3.5+** |
| `go` | **1.26.x** to build |
| Docker / buildah / podman | Image build/push |
| MFT (`mst`, `mlxfwreset`) | Host SLR when DPF asks for SystemLevelReset |

```bash
kubectl version --client
helm version
go version
docker version 2>/dev/null || podman version
mst version 2>/dev/null || true
```

### (b) Cluster apps — install procedure

**Kubernetes minor must be v1.36.x** (adapter pin; e.g. k3s `v1.36.4+k3s1`).
Install apps into **dedicated** namespaces — **not** into `dpf-operator-system`.

#### Verify first

```bash
kubectl version
kubectl get crd applications.argoproj.io certificates.cert-manager.io \
  nodefeaturerules.nfd.k8s-sigs.io
kubectl get pods -n cert-manager
kubectl get pods -n argocd
kubectl get pods -n node-feature-discovery
```

#### cert-manager

```bash
helm repo add jetstack https://charts.jetstack.io
helm repo update
kubectl create namespace cert-manager --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install cert-manager jetstack/cert-manager \
  -n cert-manager --set crds.enabled=true --wait
kubectl get pods -n cert-manager
```

#### Argo CD (namespace **must** be `argocd`)

LCM lab defaults and `DPFOperatorConfig` use `overrides.argoCDNamespace: argocd`.
Do **not** install Argo into `dpf-operator-system`.

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install argo-cd argo/argo-cd -n argocd --wait \
  --set configs.params.'application\.namespaces'="{argocd,dpf-operator-system}"
kubectl get pods -n argocd
kubectl get crd applications.argoproj.io
```

If Argo was previously installed in the wrong namespace, uninstall it and
reinstall into `argocd` (see Troubleshooting).

#### Node Feature Discovery (NFD)

Required so DPF Helm can apply its `NodeFeatureRule` (`dpu-detection-rule`) and
so the adapter lab deploy can apply `opi-nvidia-bluefield-profile`.

```bash
helm repo add nfd https://kubernetes-sigs.github.io/node-feature-discovery/charts
helm repo update
helm upgrade --install node-feature-discovery nfd/node-feature-discovery \
  -n node-feature-discovery --create-namespace --wait
kubectl get crd nodefeaturerules.nfd.k8s-sigs.io
kubectl get pods -n node-feature-discovery
```

#### NAD / Multus (Milestone 1)

| Fact | Detail |
|---|---|
| OPI | Has **no** NAD API; do not create OPI NADs for Milestone 1 |
| DPF | May deploy Multus / NAD-related **DPUServices** after `DPFOperatorConfig`; they often stay “not ready” until Create/provisioning advances |
| Lab default | LCM-created `DPFOperatorConfig` disables kamaji/static; Multus is **not** something you Helm-install by hand for Goal-01 |
| Action | **None for Milestone 1.** Ignore Multus/NAD “not ready” in operator logs until Milestone 2/3. If a future profile requires Multus, install it as a cluster CNI prereq — outside this adapter |

#### Clean slate check

```bash
kubectl get ns | grep -E 'dpf-operator|opi-nvidia' || echo "clean"
helm list -A | grep dpf-operator || echo "no dpf-operator release"
```

### (c) BlueField / host — procedure

```bash
# Identity
hostname -s
kubectl get nodes -o wide

# BF-3 PCI (vendor 15b3)
lspci -nn | grep -i 15b3 || echo "FAIL: no BlueField PCI"
lspci -nn -d 15b3: | head -20

# Drivers / MFT (needed for SLR later)
ip -br link | head -40
sudo mst start
ls /dev/mst/
# Want a primary …_pciconf0 device when you run mlxfwreset
```

| Check | Want |
|---|---|
| Card | **BlueField-3** (BF-2 is observe-only for Create) |
| High-speed PFs | Link up as required by your fabric (`enp*f0` / `f1` style) |
| RShim `tmfifo_net0` | Optional for console; **not** the DPF OOB bridge member |
| Egress | NGC Helm + container registries |

**OOB bridge `br-dpu` (needed before DPU leaves `DPUOOBBridgeNotConfigured`):**

DPF expects a host Linux bridge named **`br-dpu`** by default
([host network prerequisites](https://networking-docs.nvidia.com/dpf/26.4.1/host-network-configuration-prerequisites)).
DPF does **not** create it.

```bash
# Existence check (enough to clear the name gate; add a cabled spare NIC later)
ip link add name br-dpu type bridge 2>/dev/null || true
ip link set br-dpu up
ip link show br-dpu

# When a spare NIC has carrier (not your primary SSH iface, not BF PFs, not tmfifo):
#   OOB=<iface>   # e.g. eno12409np1
#   ip link set "$OOB" master br-dpu
#   ip link set "$OOB" up
#   dhclient -v br-dpu   # or static IP on br-dpu for that network
```

Do **not** `helm install dpf-operator` yourself — LCM does that.

### (d) Seed NVIDIA `DPU` CRD (clean-cluster chicken-egg)

On a **fresh** host, `DPU.provisioning.dpu.nvidia.com` is absent. The adapter
manager **watches** that kind; without the CRD it CrashLoops (`cache sync`
timeout) and **never** runs `EnsureInstalled`.

**Before** applying OPI `DpuOperatorConfig` (and ideally right after / with
adapter deploy):

```bash
cd <opi-nvidia-dpf-adapter>
# Minimal:
kubectl apply -f test/e2e/crds/dpf/provisioning.dpu.nvidia.com_dpus.yaml
# Or all vendored fixtures (Helm adopts later):
kubectl apply -f test/e2e/crds/dpf/

kubectl get crd dpus.provisioning.dpu.nvidia.com
kubectl -n opi-nvidia-dpf-adapter-system rollout restart \
  deploy/opi-nvidia-dpf-adapter-controller-manager
kubectl -n opi-nvidia-dpf-adapter-system rollout status \
  deploy/opi-nvidia-dpf-adapter-controller-manager --timeout=120s
```

If Helm later complains about CRD ownership, see Troubleshooting.

---

## Procedure

Replace `IMG` with your registry/tag.

### 1) OPI `dpu-operator` (CRDs + controller)

```bash
export KUBECONFIG_HOST=$HOME/.kube/config
# Build/push/deploy OPI dpu-operator (upstream-certmanager profile) per that repo.
kubectl get crd dpuoperatorconfigs.config.openshift.io
kubectl -n openshift-dpu-operator get deploy,pods
kubectl apply -f <path-to-dpu-operator>/config/crd/bases/
```

### 2) Deploy this adapter (lab profile)

`make deploy` defaults to **`DEPLOY_PROFILE=lab`**: hardware VSP + NFD
`NodeFeatureRule` for BF PCI labeling. Kind/CI: `make deploy-kind`.

```bash
cd <opi-nvidia-dpf-adapter>
export IMG=<registry>/opi-nvidia-dpf-adapter:<tag>

make docker-build docker-push IMG=$IMG
make deploy IMG=$IMG

# Seed DPU CRD if not already done (prereq §d)
kubectl get crd dpus.provisioning.dpu.nvidia.com || \
  kubectl apply -f test/e2e/crds/dpf/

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

### 3) Enable LCM → Helm-install `dpf-operator` (and wait for siblings)

**User action:** apply OPI enablement only.  
**LCM action:** Helm-installs `dpf-operator`, then **creates** NVIDIA
`DPFOperatorConfig` when absent (lab defaults: `argoCDNamespace=argocd`,
`installViaHostAgent`, kamaji/static disabled). You do **not** apply
`dpfoperatorconfig-lab.yaml` on the happy path.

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

**Verify** (no create step for you):

```bash
# Helm release + operator manager
kubectl -n dpf-operator-system get deploy,pods

# LCM-created NVIDIA config + siblings (provisioning / dpuservice / hostagent)
kubectl -n dpf-operator-system get dpfoperatorconfig
kubectl rollout status -n dpf-operator-system \
  deploy/dpf-provisioning-controller-manager \
  deploy/dpuservice-controller-manager --timeout=300s

kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
# Want: VendorOperatorSupported=True, VendorOperatorReady=True
```

Do **not** block on NVIDIA `DPFOperatorConfig` phase Pending or Multus/NAD
DPUServices “not ready”. If `dpfoperatorconfig` is missing, see Troubleshooting.

### 4) `VendorDPUReady` (optional for Milestone 1 core)

Requires a live DPF `DPU` phase=`Ready` (Create path + `br-dpu` + optional SLR).
See Milestone 2/3 for OPI `DataProcessingUnit` Create. Adapter **never** runs
`mlxfwreset`.

```bash
ip link show br-dpu
# After DPU Rebooting / SystemLevelReset:
#   sudo mlxfwreset -d /dev/mst/<bf-device> -y -l 4 --sync 0 r

kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\t"}{.message}{"\n"}{end}'
```

Deferring `VendorDPUReady` is allowed if Helm/LCM + VSP are proven.

---

## Troubleshooting

### NVIDIA `DPFOperatorConfig` missing or stuck terminating

LCM should create it. Break-glass only:

```bash
kubectl -n dpf-operator-system patch dpfoperatorconfig dpfoperatorconfig \
  --type=merge -p '{"metadata":{"finalizers":[]}}' --ignore-not-found
kubectl apply -f config/samples/dpfoperatorconfig-lab.yaml
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite
```

### Argo in the wrong namespace

Uninstall the bad release and reinstall into **`argocd`** (prereq §b). Clear
stuck Applications / finalizers if needed. Confirm:

```bash
kubectl get deploy -n argocd | grep -i server
kubectl -n dpf-operator-system get dpfoperatorconfig dpfoperatorconfig \
  -o jsonpath='{.spec.overrides.argoCDNamespace}{"\n"}'
# want: argocd
```

### Helm CRD ownership (`meta.helm.sh/release-*` / “invalid ownership metadata”)

Hit when seeded CRDs or a prior Helm release disagree with the new chart.

```bash
# Inspect
kubectl get crd dpus.provisioning.dpu.nvidia.com -o yaml | grep -E 'meta.helm|helm.sh'

# Adopt for the dpf-operator release (names must match your Helm release)
HELM_REL=dpf-operator
HELM_NS=dpf-operator-system
kubectl annotate crd dpus.provisioning.dpu.nvidia.com \
  meta.helm.sh/release-name=$HELM_REL meta.helm.sh/release-namespace=$HELM_NS --overwrite
kubectl label crd dpus.provisioning.dpu.nvidia.com \
  app.kubernetes.io/managed-by=Helm --overwrite

# Or, if your Helm client supports it during a one-shot repair:
# helm upgrade --install … --take-ownership
```

Repeat for other DPF CRDs Helm complains about. Prefer labeling/annotating the
seeded CRDs over deleting live CRDs that already have CRs.

### NAD / Multus noise

Expected until Create. Do not invent OPI NADs for Milestone 1. Confirm Multus
is not a hard fail for `VendorOperatorReady` (siblings Available is the gate).

### Hostagent pod (`*-dms`) stuck Terminating

Usually `rshim` init ignoring SIGTERM:

```bash
kubectl -n dpf-operator-system delete pod <node>-dms --force --grace-period=0
# DPFOperatorConfig should recreate it
```

---

## Final verify

```bash
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
kubectl get deploy,pods -n dpf-operator-system
kubectl -n dpf-operator-system get dpfoperatorconfig
kubectl get pods -n opi-nvidia-dpf-adapter-system
kubectl get nodefeaturerule opi-nvidia-bluefield-profile
```

---

## Minimal command map

| Step | Who | Action |
|---|---|---|
| Prereqs | You | Cluster apps (cert-manager, Argo in `argocd`, NFD) + BF host/`br-dpu` + seed DPU CRD |
| 1 | You | Deploy OPI `dpu-operator` |
| 2 | You | `make deploy` (lab VSP + NFD label rule) |
| 3 | You → LCM | Apply OPI `DpuOperatorConfig`; LCM Helm-installs DPF **and** creates NVIDIA `DPFOperatorConfig` |
| 3 verify | You | Siblings Available + `VendorOperatorReady=True` |
| 4 | You (optional) | Create/`br-dpu`/SLR → `VendorDPUReady` |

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
