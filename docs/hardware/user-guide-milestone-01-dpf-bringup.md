# User guide — Milestone 1: Bring up `dpf-operator` via OPI

> **Historical reference.** For a fresh dh5 lab run use
> [user-guide-milestones.md](../user-guide-milestones.md)
> (`make hardware-bringup` …). This guide keeps LCM bring-up detail.

**Order (historical):** this guide → [Milestone 2 Observe](user-guide-milestone-02-observe.md)
→ [Milestone 3 Create](user-guide-milestone-03-create.md).

**Goal:** install NVIDIA **`dpf-operator` v26.4.0** through the OPI LCM adapter
(no manual `helm install dpf-operator`), with hardware VSP Ready.

Validated on single-node k3s + BlueField-**3**. Paste log:
`working-directory/GOAL-01-deploy-dpf-operator.md`.

What the adapter is / roadmap: [adapter-overview.md](../adapter-overview.md).

---

## Pass criteria

| Check | Want |
|---|---|
| Adapter managers + hardware VSP | Running; VSP `1/1` (not kind mock `2/2`) |
| `dpf-operator-controller-manager` | Available |
| `dpf-provisioning-controller-manager` + `dpuservice-controller-manager` | Available |
| OPI `DpuOperatorConfig` | `VendorOperatorSupported=True`, `VendorOperatorReady=True` |
| NVIDIA `DPFOperatorConfig` | Present (LCM-created) |
| NFD rule | `NodeFeatureRule/opi-nvidia-bluefield-profile` |
| `VendorDPUReady` | Optional until M3 Create produces a Ready DPF `DPU` |

---

## Procedure

### Step 0 — Prerequisites (before `make deploy`)

LCM **checks** cert-manager / Argo / Multus NAD CRD / k8s minor; it does
**not** install them. Install Multus **here** (with cert-manager / Argo),
**before** `make deploy` / DPF — not mid-Create. Late Multus on k3s is how
we ended up in CNI circus (NotReady).

#### 0a — Tools

```bash
kubectl version --client
helm version   # v3.5+
go version     # 1.26.x to build
docker version 2>/dev/null || podman version
```

**Manual / customization:** use your registry credentials for image push.

#### 0b — Cluster apps (dedicated namespaces)

**Kubernetes server minor must be v1.36.x** (adapter pin).

```bash
# cert-manager
helm repo add jetstack https://charts.jetstack.io && helm repo update
kubectl create namespace cert-manager --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install cert-manager jetstack/cert-manager \
  -n cert-manager --set crds.enabled=true --wait

# Argo CD — namespace MUST be argocd; comma-separated application.namespaces
helm repo add argo https://argoproj.github.io/argo-helm && helm repo update
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install argo-cd argo/argo-cd -n argocd --wait \
  --set configs.params.'application\.namespaces'="argocd\,dpf-operator-system"
# Must NOT become "[argocd dpf-operator-system]". If it does:
#   make platform-fix-argo-namespaces

# NFD
helm repo add nfd https://kubernetes-sigs.github.io/node-feature-discovery/charts
helm upgrade --install node-feature-discovery nfd/node-feature-discovery \
  -n node-feature-discovery --create-namespace --wait

# Multus on k3s — careful recipe (rke2-multus + k3s CNI paths).
# Do NOT apply thick multus-daemonset as primary; that caused NotReady.
# Full write-up: docs/hardware/multus-k3s.md
cd ~/opi-nvidia-dpf-adapter
make platform-fix-multus
# Want: Multus pods Running, node Ready, NAD CRD present
kubectl get crd network-attachment-definitions.k8s.cni.cncf.io
kubectl get nodes
```

**Manual / customization after this step:**

| Item | Requirement |
|---|---|
| Argo namespace | `argocd` only (not `dpf-operator-system`) |
| `application.namespaces` | Exactly `argocd,dpf-operator-system` |
| Multus | Healthy **before** adapter/DPF; CRD + Running pods; node stays Ready |
| Kamaji | LCM H1 with lab `--ensure-dpu-cluster` (or break-glass `make platform-kamaji`) |

#### 0c — Host / BlueField

```bash
hostname -s
kubectl get nodes -o wide
lspci -nn -d 15b3: | head
# br-dpu (DPF OOB bridge name — DPF does not create it)
ip link add name br-dpu type bridge 2>/dev/null || true
ip link set br-dpu up
ip link show br-dpu
```

**Manual / customization after this step:** attach a cabled spare NIC to
`br-dpu` when you have one; put VIP / host IP on that L2 as in lab map
(`working-directory/GOAL-03-create-dpu.md`). Card must be **BlueField-3** for
Create (M3); BF-2 is Observe-only.

#### 0d — Seed DPF `DPU` CRD (chicken-egg)

```bash
cd ~/opi-nvidia-dpf-adapter
make install-dpf-crds    # also runs as part of make deploy
kubectl get crd dpus.provisioning.dpu.nvidia.com
```

**Manual / customization:** do **not** `kubectl apply -f test/e2e/crds/dpf/`
(applies kustomization.yaml as an object). Do **not** Helm-install
`dpf-operator` by hand — LCM does that in step 3.

---

### Step 1 — OPI `dpu-operator` (images + deploy + webhook cert)

Use the **lab** image path on Ubuntu/k3s. Do **not** run upstream
`task build-image-all` on dh5 — it multi-arch builds (arm64 under qemu) and
trips old buildah (`:z`, `--pull=never`). The adapter wraps the working
amd64-only flow.

#### 1a — Code + images

```bash
# dpu-operator tree: SPI + SFC combined lab branch (created in clean e2e Step 2)
cd ~/dpu-operator
git branch --show-current   # want: lab/spi-sfc-e2e

# Build+push amd64 Hub tags (manager, daemon, NRI) — one command:
cd ~/opi-nvidia-dpf-adapter
REGISTRY=docker.io/sknrao DPU_OPERATOR_DIR=~/dpu-operator make operator-build-push
# Want: OK dpu-operator / OK dpu-daemon / OK network-resources-injector
# (script: scripts/bringup/build-push-dpu-operator.sh — must be present on the lab host)
```

#### 1b — Deploy controller + CRDs + webhook (one command)

Do **not** call raw `task deploy-1c` on dh5 after Level E. It races Terminating
CRDs (`vendorproviders` can vanish) and can exit non-zero on a pod `--all`
`NotFound` while the manager is already Available. Use the lab wrapper
(idempotent — safe if deploy already succeeded):

```bash
cd ~/opi-nvidia-dpf-adapter
REGISTRY=docker.io/sknrao DPU_OPERATOR_DIR=~/dpu-operator make operator-deploy
# Want: OK dpu-operator deploy
# Gate: manager 1/1; webhook-server-cert; CRDs dpuoperatorconfigs + vendorproviders + servicefunctionchains
```

Script: `scripts/bringup/deploy-dpu-operator.sh` (waits out Terminating CRDs, runs
`deploy-1c` with `DEPLOY_PROFILE=upstream-certmanager`, re-applies `config/crd`,
ensures webhook cert, Ready gate).

**Gate before Step 2:** script printed `OK dpu-operator deploy`.

**Manual / customization:** OpenShift may use service-ca instead of cert-manager.
Lab helpers stay out of SFC PR #8.
---

### Step 2 — Deploy this adapter (lab profile)

```bash
cd ~/opi-nvidia-dpf-adapter
export IMG=docker.io/sknrao/opi-nvidia-dpf-adapter:spi-sfc-e2e   # change tag as needed
docker login docker.io   # or: CONTAINER_TOOL=podman podman login docker.io
make docker-build docker-push IMG=$IMG
# If build fails: COPY config/mappings — ensure .dockerignore un-ignores
# config/mappings/** (required for /mappings in the image).
# Gate before deploy — ImagePullBackOff means push failed:
docker manifest inspect "$IMG" >/dev/null && echo "OK Hub $IMG" \
  || skopeo inspect --override-os linux --override-arch amd64 \
       "docker://${IMG#docker.io/}" >/dev/null && echo "OK Hub $IMG"
make deploy IMG=$IMG          # DEPLOY_PROFILE=hardware (hardware VSP + NFD rule)

kubectl -n opi-nvidia-dpf-adapter-system rollout status \
  deploy/opi-nvidia-dpf-adapter-controller-manager --timeout=300s
kubectl -n opi-nvidia-dpf-adapter-system get pods \
  -l app.kubernetes.io/component=vsp -o wide
# Want: 1/1, container=vsp only
kubectl get nodefeaturerule opi-nvidia-bluefield-profile
```

**Manual / customization after this step:** Kind/CI uses `make deploy-kind`.
Image must match `$IMG` on the Deployment. Do **not** wait on
`ImagePullBackOff` — fix Hub tag / login / push first.

---

### Step 3 — Enable LCM (installs `dpf-operator`)

**You:** apply OPI enablement. **LCM:** Helm-installs pinned `dpf-operator`
and creates NVIDIA `DPFOperatorConfig` when absent.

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

kubectl -n dpf-operator-system get deploy,pods
kubectl -n dpf-operator-system get dpfoperatorconfig
kubectl rollout status -n dpf-operator-system \
  deploy/dpf-provisioning-controller-manager \
  deploy/dpuservice-controller-manager --timeout=300s

kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
# Want: VendorOperatorSupported=True, VendorOperatorReady=True
```

**Manual / customization after this step:**

| Item | Note |
|---|---|
| Do not apply `dpfoperatorconfig-hardware.yaml` on happy path | LCM creates it |
| Multus already from Step 0b | If `NetworkFunctionNADError`, re-run `make platform-fix-multus` — do not defer to M3 |
| Pin | `v26.4.0` via annotation; support window `[v26.4.0, v27.0.0)` |

---

### Step 4 — Milestone 1 PASS → Milestone 2

```bash
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
kubectl get deploy,pods -n dpf-operator-system
kubectl get pods -n opi-nvidia-dpf-adapter-system
```

When Pass criteria are green, continue to
[Milestone 2 — Observe](user-guide-milestone-02-observe.md).
Do **not** jump to Create (M3) yet.

`VendorDPUReady` may wait until M3 produces a Ready DPF `DPU`.

---

## Appendix — Troubleshooting

### Helm CRD ownership / “invalid ownership metadata”

Fixed in adapter (`TakeOwnership` + `make install-dpf-crds` stamps). Break-glass
on old images:

```bash
HELM_REL=dpf-operator; HELM_NS=dpf-operator-system
for crd in $(kubectl get crd -o name | grep '\.dpu\.nvidia\.com$'); do
  kubectl annotate "$crd" meta.helm.sh/release-name=$HELM_REL \
    meta.helm.sh/release-namespace=$HELM_NS --overwrite
  kubectl label "$crd" app.kubernetes.io/managed-by=Helm --overwrite
done
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite
```

### NVIDIA `DPFOperatorConfig` missing

```bash
kubectl apply -f config/samples/dpfoperatorconfig-hardware.yaml
kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite
```

### Argo wrong namespace or bracket `application.namespaces`

```bash
make platform-fix-argo-namespaces
# want: argocd,dpf-operator-system
```

### OPI `Ready=False` / `NetworkFunctionNADError`

```bash
# Careful k3s Multus — never thick-as-primary mid-flight
make platform-fix-multus
kubectl get crd network-attachment-definitions.k8s.cni.cncf.io
```

### Hostagent `*-dms` stuck Terminating

```bash
kubectl -n dpf-operator-system delete pod <node>-dms --force --grace-period=0
```

### Host join-surface (Argo / tooling only)

```bash
API_SERVER_HOST=172.22.1.5 make platform-k3s-join-surface
```

DPU Create join targets **Kamaji VIP**, not this host join surface (M3).

### Static → Kamaji cutover

See [Milestone 3 Appendix](user-guide-milestone-03-create.md) (delete OPI DPU
before swapping `DPUCluster`).

---

## Related

| Doc | Role |
|---|---|
| [user-guide-milestone-02-observe.md](user-guide-milestone-02-observe.md) | **Next** — Observe |
| [user-guide-milestone-03-create.md](user-guide-milestone-03-create.md) | Create (after M2) |
| [adapter-overview.md](../adapter-overview.md) | Adapter vs DPU/DPF operators |
| [lcm-preflight-deps.md](../lcm-preflight-deps.md) | Preflight gates |
| [hybrid-integration-design.md](../hybrid-integration-design.md) | Implementation contract |
