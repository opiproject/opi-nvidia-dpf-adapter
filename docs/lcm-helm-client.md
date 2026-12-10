# Install and adopt DPF through a Helm client

## Issue

`EnsureInstalled` had a pinned `InstallConfig` and a detecting installer.
There was no Helm SDK. A later step could have:

- shelled out to `helm` with user `--set` / chart URL
- created a second release next to the existing `dpf-operator`
- adopted the live lab release even though Helm, not this adapter, owns it

Done-when: fresh-install and already-installed cases converge on **one**
release: `dpf-operator-system/dpf-operator@v26.4.0` owned by
`opi-nvidia-dpf-adapter`.

## Fix

`pkg/lifecycle/helm_client.go` is the dedicated Helm SDK.

| Piece | Role |
|---|---|
| `HelmClient` | `GetRelease` / `Install` / `Upgrade`. No CLI. |
| `MemoryHelmClient` | In-process SDK used by tests. Same map key = one release. |
| `HelmInstaller` | NVIDIA: install if absent; claim a matching pin when `adopt-existing=true`; otherwise adopt only if already owned. |
| `SafeHelmValues` | Only `kamajiClusterManager.disable=true` and `monitoring.disable=true`. Rejects `HelmArgs`. |
| `LifecycleManager.Helm` | Wired in `cmd/main.go` as `SDKHelmClient`. Observes Helm Secrets and installs/upgrades the pinned `dpf-operator` chart from NGC. Missing storage falls through to `DetectingInstaller`. |

`go.mod` stays on **Go 1.26.0** with `toolchain go1.26.11`. Direct
Kubernetes modules are the 1.36 line listed in `config/versions.yaml`
`kubernetes.goModules` (`apimachinery` v0.36.5; `api`, `client-go`, and
`apiextensions-apiserver` v0.36.2). Production imports `helm.sh/helm/v3`
via `SDKHelmClient`. `SecretHelmClient` still reads `helm.sh/release.v1`
Secrets for observe/adopt.
`cmd/main.go` sets `Client.Cache.DisableFor` to `corev1.Secret` so
the manager does not start a cluster-wide Secret informer (RBAC is
get/list/update/patch, not watch). The chart pin stays in
`config/versions.yaml`. Owned upgrades and rollback are documented in
[lcm-version-pin.md](lcm-version-pin.md). Uninstall still refuses
unmanaged releases.
`ClusterHelmClient` is the Kind probe path only. It refuses the live
release name `dpf-operator`. Install and Upgrade on `SDKHelmClient` set
`TakeOwnership=true` so CRDs that already exist are adopted instead of
failing with `invalid ownership metadata`.

### Adopt gate

| Existing release | Action |
|---|---|
| none | `installed` — write the pinned owned release |
| owner = `opi-nvidia-dpf-adapter` | already owned — upgrade onto the pin if drifted; same version is `noop` |
| `owner=helm` **and** identity is the pin **and** `lifecycle.opi.nvidia.com/adopt-existing=true` | `adopted` — stamp adapter owner + `mode=adopted`. No upgrade, no uninstall, no second release. Helm `owner=helm` stays on the Secret. Cleanup defaults to retain. |
| any other owner, or `owner=helm` without the annotation, or a version that is not the pin | `unmanaged` — do not stamp, do not upgrade, do not create a second release |

Identity both paths must share:

```
dpf-operator-system/dpf-operator@v26.4.0
```

## Commands and versions

```bash
cd opi-nvidia-dpf-adapter
GOTOOLCHAIN=go1.26.0 go test ./pkg/lifecycle/ -count=1 \
  -run 'TestHelmFresh|TestHelmAlready|TestHelmFreshAndAdopted|TestHelmAdopts|TestHelmDoesNotAdopt|TestHelmUpgrade|TestSafeHelm|TestEnsureInstalledHelm|TestHelmClientSource|TestSupportedUpgrade|TestSameVersion|TestUnsupported|TestDowngrade|TestConcurrent|TestUpgradeFailure|TestTimeout|TestUnknown|TestRetry|TestSuccessfulRollback|TestFailedRollback'
GOTOOLCHAIN=go1.26.0 go test ./pkg/lifecycle/ -count=1
```

| Tool / pin | Version |
|---|---|
| Go | 1.26.0 |
| Kubernetes | v1.36.4 (`kubernetes.version`) |
| Kubernetes modules | `kubernetes.goModules` in `config/versions.yaml` |
| DPF chart | `dpf-operator` v26.4.0 |
| Chart repo | `https://helm.ngc.nvidia.com/nvidia/doca` |
| Release / namespace | `dpf-operator` / `dpf-operator-system` |
| Owner label | `lifecycle.opi.nvidia.com/owner=opi-nvidia-dpf-adapter` |

Read-only check on a cluster (do **not** helm-install or helm-uninstall):

```bash
kubectl version
helm get metadata dpf-operator -n dpf-operator-system
kubectl get secret -n dpf-operator-system -l owner=helm \
  -o jsonpath="{range .items[*]}{.metadata.name} owner={.metadata.labels.owner}{\"\\n\"}{end}"
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath="{range .status.conditions[*]}{.type}={.status}/{.reason}{\"\\n\"}{end}"
```

If `helm get metadata` shows `v26.4.0` and the Secret still has only
`owner=helm`, HelmInstaller reports `unmanaged` unless
`DpuOperatorConfig` has `lifecycle.opi.nvidia.com/adopt-existing=true`.
That annotation is the only consent to claim the live pin. Do not
helm-install or helm-uninstall. `ClaimRelease` re-Gets the Secret,
retries 409s, and skips a second write when owner+mode are already
stamped. It uses a lock that is not the Helm install lock (nested
acquire deadlocks).

Identity both owned paths share: `dpf-operator-system/dpf-operator@v26.4.0`.
