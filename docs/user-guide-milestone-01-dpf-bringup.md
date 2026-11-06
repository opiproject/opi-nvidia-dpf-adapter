# User guide — Milestone 1: `dpf-operator` bring-up via OPI

Minimal host-cluster path to install NVIDIA **`dpf-operator` v26.4.0** through
the OPI LCM adapter (no manual `helm install dpf-operator`).

This is the condensed procedure validated on a single-node k3s lab. It is the
seed of the adapter user guide.

---

## Pass criteria

| Check | Want |
|---|---|
| `dpf-operator-controller-manager` | Available |
| `dpf-provisioning-controller-manager` + `dpuservice-controller-manager` | Available |
| `DpuOperatorConfig` | `VendorOperatorSupported=True`, `VendorOperatorReady=True`, `VendorDPUReady=True` |
| Adapter managers + hardware VSP | Running / Ready (`1/1`, container=`vsp`) |

OPI condition `Ready=False` / `FinalizerAdded` is **expected** on a host-only
bring-up (daemon-owned). Ignore a stuck `kamaji-etcd-defrag-job` when kamaji
is disabled.

DPU-side Kubernetes is **out of scope**.

---

## Prerequisites (cluster)

Already present before you start:

| Item | Requirement |
|---|---|
| Kubernetes | Host cluster reachable (`kubectl`) |
| cert-manager | Installed; CRD `certificates.cert-manager.io` |
| Argo CD | Installed in namespace **`argocd`** (not `dpf-operator-system`); CRD `applications.argoproj.io` |
| Clean slate | No leftover `dpf-operator` Helm release / `opi-nvidia-dpf-adapter-system` fighting you |

```bash
kubectl get crd applications.argoproj.io certificates.cert-manager.io
kubectl get pods -n argocd
kubectl get pods -n cert-manager
helm list -A | grep -E 'dpf-operator|argo|cert-manager' || true
```

**Build/push tools on the machine that builds images:** Go 1.26+,
`kubectl`, `helm`, Docker **or** Podman (`CONTAINER_TOOL=podman`), plus
buildah/podman if you build OPI `dpu-operator` from source.

---

## Procedure

Replace `IMG` with your registry/tag.

### 1) OPI `dpu-operator` (CRDs + controller)

```bash
# From opiproject/dpu-operator (or your fork), upstream-certmanager profile:
export KUBECONFIG_HOST=$HOME/.kube/config   # or /etc/rancher/k3s/k3s.yaml
# Build/push/deploy per that repo’s Taskfile (DEPLOY_PROFILE=upstream-certmanager).
# Confirm:
kubectl get crd dpuoperatorconfigs.config.openshift.io
kubectl -n openshift-dpu-operator get deploy,pods
```

Keep OPI CRD bases available later for VSP:

```bash
# If DataProcessingUnit / ServiceFunctionChain CRDs are missing after undeploys:
kubectl apply -f <path-to-dpu-operator>/config/crd/bases/
```

### 2) Deploy this adapter

```bash
cd <opi-nvidia-dpf-adapter>
export IMG=<registry>/opi-nvidia-dpf-adapter:<tag>
# Optional if no Docker: export CONTAINER_TOOL=podman

make docker-build docker-push IMG=$IMG
make deploy IMG=$IMG

kubectl -n opi-nvidia-dpf-adapter-system rollout status \
  deploy/opi-nvidia-dpf-adapter-controller-manager
```

Tree must include: writable Helm dirs (`emptyDir` helm-cache / tmp), and
`helm-installer` ClusterRole covering install RBAC. If `make deploy` regresses
those, re-apply from `config/manager` + `config/rbac`.

### 3) Enable LCM → Helm-install `dpf-operator`

On CRDs that reject `spec.vendor`, use **annotations only**:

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

Wait until Helm has created the release and the operator manager is up:

```bash
kubectl -n dpf-operator-system get deploy,pods
kubectl get dpuoperatorconfig dpu-operator-config -o yaml | sed -n '/status:/,$p'
# Want: VendorOperatorSupported=True
# VendorOperatorReady may stay Installing until step 4
```

**Do not** `helm install` `dpf-operator` yourself.

### 4) Apply NVIDIA `DPFOperatorConfig` (siblings)

Required fields: `provisioningController` + `installViaHostAgent`.
Point Argo at namespace `argocd`; disable kamaji for a simple host path:

```bash
kubectl apply -f config/samples/dpfoperatorconfig-lab.yaml
# Or the inline equivalent in that sample.

kubectl rollout status -n dpf-operator-system \
  deploy/dpf-provisioning-controller-manager \
  deploy/dpuservice-controller-manager --timeout=300s
```

**PASS for this step:** sibling Deployments Available.  
Do **not** block on `DPFOperatorConfig` `Ready=False` / Pending DPUServices.

If the object is stuck terminating, clear finalizers then re-apply:

```bash
kubectl -n dpf-operator-system patch dpfoperatorconfig dpfoperatorconfig \
  --type=merge -p '{"metadata":{"finalizers":[]}}'
```

Nudge LCM:

```bash
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite
# Want: VendorOperatorReady=True
```

### 5) Hardware VSP (lab BlueField)

Default `make deploy` VSP is mock (`2/2`). Switch to the hardware overlay:

```bash
kubectl label node <node> hardware.opiproject.org/profile=nvidia-bluefield --overwrite

# Pin overlay image to the same IMG used in step 2
cd <opi-nvidia-dpf-adapter>
# Prefer repo kustomize if system kustomize is missing:
./bin/kustomize build config/overlays/hardware-vsp | kubectl apply -f -
# Fallback: kubectl apply -k config/overlays/hardware-vsp

kubectl -n opi-nvidia-dpf-adapter-system delete pod \
  -l app.kubernetes.io/component=vsp --wait=false
kubectl -n opi-nvidia-dpf-adapter-system get pods \
  -l app.kubernetes.io/component=vsp -o wide
# Want: 1/1 Running, containers=vsp only
```

### 6) `VendorDPUReady` (host System-Level Reset)

If `VendorDPUReady=False` / `Rebooting` with `rebootMethod=SystemLevelReset`,
DPF is waiting for NVCONFIG to take effect. The adapter **does not** reset
the host.

On the **host** (MFT installed), preferred path:

```bash
sudo mst start
ls /dev/mst/    # use primary …_pciconf0, not .1
sudo mlxfwreset -d /dev/mst/<bf-device> -y -l 4 --sync 0 r
```

Use **level 4** (Warm Reboot). Add `--sync 0` if you hit `fsm sync timed out`.
Fallback: host `reboot`. Have console/BMC; single-node control planes go
offline briefly.

After the node is Ready again:

```bash
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite
kubectl get dpuoperatorconfig dpu-operator-config -o yaml | sed -n '/status:/,$p'
# Want: VendorDPUReady=True
```

Skipping this step leaves `VendorDPUReady` False; Helm/LCM bring-up can still
be considered proven if you explicitly defer DPU Ready.

---

## Final verify

```bash
kubectl get dpuoperatorconfig dpu-operator-config -o yaml | sed -n '/status:/,$p'
kubectl get deploy,pods -n dpf-operator-system
kubectl get pods -n opi-nvidia-dpf-adapter-system
```

---

## Minimal command map

| Step | Action |
|---|---|
| 1 | Deploy OPI `dpu-operator` |
| 2 | `make deploy` this adapter |
| 3 | Apply `DpuOperatorConfig` (vendor annotations) → LCM Helm-installs DPF |
| 4 | Apply `config/samples/dpfoperatorconfig-lab.yaml` → siblings + `VendorOperatorReady` |
| 5 | Hardware-vsp overlay → VSP `1/1` |
| 6 | `mlxfwreset -l 4 --sync 0` (if needed) → `VendorDPUReady` |

---

## Related docs

| Doc | Role |
|---|---|
| [hybrid-integration-design.md](hybrid-integration-design.md) | Implementation contract |
| [lcm-ensure-installed.md](lcm-ensure-installed.md) | EnsureInstalled flow |
| [lcm-preflight-deps.md](lcm-preflight-deps.md) | cert-manager / Argo / k8s gates |
| [lcm-version-pin.md](lcm-version-pin.md) | Chart pin `v26.4.0` |
| [vsp.md](vsp.md) | VSP / BlueField details |
