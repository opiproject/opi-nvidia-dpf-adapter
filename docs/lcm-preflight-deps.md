# Preflight DPF dependencies

## Issue

`EnsureInstalled` treated a detected DPF CRD (`DPU`) plus an in-window
version pin as success. That produced:

```
ensure installed vendor=nvidia action=detected
  installed=v26.4.0 skew=Supported ready=true
VendorOperatorSupported=True/Supported
```

The same cluster was missing DPF v26.4 Helm prerequisites:

| Prerequisite | DPF table | What preflight checks |
|---|---|---|
| Kubernetes | v1.36.4 pin | same minor, including a `+k3s` build |
| cert-manager | required | CRDs present |
| Argo CD | required (DPUService) | API plus `application.namespaces` |
| Kamaji | conditional / LCM-owned (H1) | With `--ensure-dpu-cluster`, the LCM installs/adopts the pinned Kamaji chart before creating the default Kamaji `DPUCluster`. Preflight still requires Kamaji when a `type=kamaji` CR already exists. Break-glass: `make platform-kamaji`. |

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
The LCM reports them and does not helm-install those charts. Kamaji is
LCM-owned when `--ensure-dpu-cluster` is on.

| Blocked on | What you see | How an operator fixes it |
|---|---|---|
| Missing Argo CD | `False/Blocked` `missing argo-cd` | Install Argo CD so `applications.argoproj.io` exists (DPF Helm prerequisites). Then the LCM reclassifies. |
| Bad Argo namespaces | `False/Blocked` `missing argo-application-namespaces` | `make platform-fix-argo-namespaces` so the ConfigMap is `argocd,dpf-operator-system` (no brackets). Restart the Argo application-controller. |
| Missing Multus NAD CRD | `False/Blocked` `missing multus` | Install Multus **before** DPF. On k3s, use [hardware/multus-k3s.md](hardware/multus-k3s.md) (`make platform-fix-multus`). The CRD alone is not enough. |
| Missing cert-manager | `False/Blocked` `missing cert-manager` | Install cert-manager so `certificates.cert-manager.io` exists. |
| Kubernetes other than 1.36 | `False/Blocked` names both versions | Upgrade the cluster to Kubernetes 1.36.x. |
| Unreachable API | `False/Blocked` `cannot reach the Kubernetes API` | Restore apiserver access / kubeconfig. The adapter does not retry an install while discovery fails. |
| Nil / missing discovery | `False/Blocked` `no cluster probe` | The manager must wire `discovery.NewDiscoveryClientForConfig` (`cmd/main.go` already does). |
| Kamaji, when a `DPUCluster` is `type=kamaji` | `False/Blocked` `missing kamaji` | Enable `--ensure-dpu-cluster` (VIP and bridge flags) so LCM installs the pin from `config/versions.yaml`. Break-glass: `make platform-kamaji`. Watch `VendorDPUClusterReady` on `DpuOperatorConfig`. A static `DPUCluster` remains the alternate path (leave ensure off). |
| Missing StorageClass / VIP flags (H1) | `VendorDPUClusterReady=False/Blocked` | Provide `--kamaji-storage-class` (default `local-path`) and required `--dpu-cluster-vip` / `--dpu-cluster-bridge`. LCM does not guess. |

A missing prerequisite must stay `Blocked`. Installing the missing
chart only to turn the condition green is not a fix of this adapter.

## Commands

```bash
# Unit: missing dep cannot look like success
GOTOOLCHAIN=go1.26.0 go test ./pkg/lifecycle/ -count=1 \
  -run 'TestCheckDependencies|TestEnsureInstalledBlocks|TestEnsureInstalledRunsWhen|TestSupportedKubernetes|TestAssessReadiness'

GOTOOLCHAIN=go1.26.0 go test ./pkg/lifecycle/ ./pkg/mapping/ ./pkg/translation/ -count=1
GOTOOLCHAIN=go1.26.0 make lint
```

Read-only inventory:

```bash
kubectl version -o json
for c in certificates.cert-manager.io issuers.cert-manager.io \
         tenantcontrolplanes.kamaji.clastix.io applications.argoproj.io \
         networkattachmentdefinitions.k8s.cni.cncf.io \
         dpus.provisioning.dpu.nvidia.com; do
  kubectl get crd "$c" >/dev/null 2>&1 && echo PRESENT "$c" || echo ABSENT "$c"
done
kubectl -n argocd get cm argocd-cmd-params-cm \
  -o jsonpath="{.data.application\\.namespaces}{\"\\n\"}"
# want: argocd,dpf-operator-system
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath="{range .status.conditions[*]}{.type}={.status}/{.reason} {.message}{\"\\n\"}{end}"
```

While Argo CD is absent the condition must be
`VendorOperatorSupported=False/Blocked` with `missing argo-cd`, not
`True/Supported` with `action=detected`.

With `--ensure-dpu-cluster`, LCM installs/adopts Kamaji then creates the
default Kamaji `DPUCluster` (ownerRef to `DpuOperatorConfig`). Preflight
still Blocks if a `type=kamaji` CR exists while Kamaji APIs are missing.
Prefer LCM over `make platform-kamaji` plus a hand-applied `DPUCluster`.
