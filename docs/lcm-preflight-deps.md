# Preflight DPF dependencies

## Issue

`EnsureInstalled` treated a detected DPF CRD (`DPU`) plus an in-window
version pin as success. On lab host dh2 that produced:

```
ensure installed vendor=nvidia action=detected
  installed=v26.4.0 skew=Supported ready=true
VendorOperatorSupported=True/Supported
```

The same cluster was missing DPF v26.4 Helm prerequisites:

| Prerequisite | DPF table | Lab notes |
|---|---|---|
| Kubernetes | v1.36.4 pin | `v1.36.4+k3s1` present |
| cert-manager | required | CRDs + deployments present |
| Argo CD | required (DPUService) | namespace `argocd` |
| Kamaji | conditional / LCM-owned (H1) | With lab `--ensure-dpu-cluster`, the LCM installs/adopts the pinned Kamaji chart before creating the default Kamaji `DPUCluster`. Preflight still requires Kamaji when a `type=kamaji` CR already exists. Break-glass: `make platform-kamaji`. |

Reporting `Supported` / `detected` while Argo CD is missing is a false
installation success. The installer never checked cluster access, the
Kubernetes minor, or those charts.

## Approach

`pkg/lifecycle/dependency_checker.go` runs after the safe-config gate
and **before** the installer.

1. Cluster access: `ServerVersion` must succeed.
2. Kubernetes minor must be `v1.36` (`config/versions.yaml`).
   `v1.36.4+k3s1` is accepted; `v1.29` / `v1.37` are not.
3. NVIDIA required APIs: `certificates.cert-manager.io`,
   `applications.argoproj.io`,
   `networkattachmentdefinitions.k8s.cni.cncf.io` (host Multus — without
   it DPF hits `NetworkFunctionNADError` and never reaches OPERATIONAL).
4. Argo CD `argocd-cmd-params-cm` key `application.namespaces` must be
   exactly the comma form `argocd,dpf-operator-system` (no Helm
   `[brackets]`). Fix with `make platform-fix-argo-namespaces`.
5. Kamaji (`tenantcontrolplanes.kamaji.clastix.io`) only when a
   `DPUCluster` has `spec.type=kamaji` (chicken-egg avoided on the lab
   path: H1 installs Kamaji before creating that CR).
Other vendors are out of scope and require their own companion.

A failed check sets `VendorOperatorSupported=False` reason `Blocked`,
skips the installer (`action=skipped`), and `AssessReadiness.Ready` is
false. The checker does not helm-install Argo or cert-manager. Kamaji
is installed by `EnsureKamaji` when `--ensure-dpu-cluster` is set (H1),
not by the preflight checker.

## How to unblock (operator, not this adapter)

These are cluster prerequisites for cert-manager / Argo / Multus / k8s.
The LCM reports them and does not helm-install those charts. Kamaji on
the lab path is LCM-owned when `--ensure-dpu-cluster` is on.

| Blocked on | What you see | How an operator fixes it |
|---|---|---|
| Missing Argo CD | `False/Blocked` `missing argo-cd` | Install Argo CD so `applications.argoproj.io` exists (DPF Helm prerequisites). Then the LCM reclassifies. |
| Bad Argo namespaces | `False/Blocked` `missing argo-application-namespaces` | `make platform-fix-argo-namespaces` so the ConfigMap is `argocd,dpf-operator-system` (no brackets). Restart the Argo application-controller. |
| Missing Multus NAD CRD | `False/Blocked` `missing multus` | Install Multus **before** DPF (`make platform-fix-multus` / [lab/lab-multus-k3s.md](lab/lab-multus-k3s.md)). CRD alone is not enough on k3s — use the careful `rke2-multus` recipe, not thick-as-primary. |
| Missing cert-manager | `False/Blocked` `missing cert-manager` | Install cert-manager so `certificates.cert-manager.io` exists. |
| Kubernetes v1.29 (or any non-1.36 minor) | `False/Blocked` names both versions | Upgrade the cluster to Kubernetes 1.36.x. This lab is already `v1.36.4+k3s1`. |
| Unreachable API | `False/Blocked` `cannot reach the Kubernetes API` | Restore apiserver access / kubeconfig. The adapter does not retry an install while discovery fails. |
| Nil / missing discovery | `False/Blocked` `no cluster probe` | The manager must wire `discovery.NewDiscoveryClientForConfig` (`cmd/main.go` already does). |
| Kamaji, when a `DPUCluster` is `type=kamaji` | `False/Blocked` `missing kamaji` | Lab: enable `--ensure-dpu-cluster` (overlay sets VIP/bridge) so LCM installs the pin from `config/versions.yaml`. Break-glass: `make platform-kamaji`. Watch `VendorDPUClusterReady` on `DpuOperatorConfig`. Static `DPUCluster` remains the alternate path (leave ensure off). |
| Missing StorageClass / VIP flags (H1) | `VendorDPUClusterReady=False/Blocked` | Provide `--kamaji-storage-class` (default `local-path`) and required `--dpu-cluster-vip` / `--dpu-cluster-bridge`. LCM does not guess. |

A missing prerequisite must stay `Blocked`. Installing the missing
chart on the lab just to turn the condition green is not a fix of this
adapter.

## Commands

```bash
# Unit: missing dep cannot look like success
GOTOOLCHAIN=go1.26.0 go test ./pkg/lifecycle/ -count=1 \
  -run 'TestCheckDependencies|TestEnsureInstalledBlocks|TestEnsureInstalledRunsWhen|TestSupportedKubernetes|TestAssessReadiness'

GOTOOLCHAIN=go1.26.0 go test ./pkg/lifecycle/ ./pkg/mapping/ ./pkg/translation/ -count=1
GOTOOLCHAIN=go1.26.0 make lint
```

Lab inventory (read-only):

```bash
ssh "${SSH_OPTS[@]}" root@<lab-host> '
k3s kubectl version -o json
for c in certificates.cert-manager.io issuers.cert-manager.io \
         tenantcontrolplanes.kamaji.clastix.io applications.argoproj.io \
         networkattachmentdefinitions.k8s.cni.cncf.io \
         dpus.provisioning.dpu.nvidia.com; do
  k3s kubectl get crd "$c" >/dev/null 2>&1 && echo PRESENT "$c" || echo ABSENT "$c"
done
k3s kubectl -n argocd get cm argocd-cmd-params-cm \
  -o jsonpath="{.data.application\\.namespaces}{\"\\n\"}"
# want: argocd,dpf-operator-system
k3s kubectl get deploy -A | grep -E "cert-manager|kamaji|argo|dpf-operator|multus"
k3s kubectl get dpucluster -A
'
```

After deploying the rebuilt image, the live NVIDIA object must flip:

```bash
ssh "${SSH_OPTS[@]}" root@<lab-host> '
k3s kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath="{range .status.conditions[*]}{.type}={.status}/{.reason} {.message}{\"\\n\"}{end}"
k3s kubectl -n opi-nvidia-dpf-adapter-system logs \
  deploy/opi-nvidia-dpf-adapter-controller-manager --tail=40 | grep "ensure installed"
'
```

Want: `VendorOperatorSupported=False/Blocked` and
`missing argo-cd`. Must **not** be `True/Supported` with
`action=detected` while Argo is absent.

Lab after deploy (2026-10-23, before prereq charts):

```
VendorOperatorSupported=False/Blocked
  DPF v26.4.0 is blocked: missing argo-cd
```

After installing DPF Helm prerequisites on dh2 (Argo CD 10.2.2,
NFD 0.19.0, maintenance-operator 0.3.0 in `dpf-operator-system`):

```
VendorOperatorSupported=True/Supported
ensure installed vendor=nvidia action=detected skew=Supported ready=true
  kubernetes=v1.36.4+k3s1 missing=
```

Historically Kamaji stayed absent with no `type=kamaji` `DPUCluster`, so
preflight did not require it. **H1:** with `--ensure-dpu-cluster`, LCM
installs/adopts Kamaji then creates the default Kamaji `DPUCluster`
(ownerRef to `DpuOperatorConfig`). Preflight still Blocks if a
`type=kamaji` CR exists while Kamaji APIs are missing (for example a
hand-applied cluster before Kamaji is ready). Prefer LCM over
`make platform-kamaji` + `dpucluster-kamaji-hardware.yaml`.
