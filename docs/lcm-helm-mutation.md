# Helm adapter mutation (live dpf-operator)

Production LCM uses `SDKHelmClient` (`pkg/lifecycle/sdk_helm_client.go`)
with `helm.sh/helm/v3`. Applying `DpuOperatorConfig` with `vendor: nvidia`
runs `EnsureInstalled`, which installs the pinned chart when absent:

| Field | Value |
|---|---|
| Chart | `dpf-operator` |
| Repo | `https://helm.ngc.nvidia.com/nvidia/doca` |
| Version | `v26.4.0` |
| Release / namespace | `dpf-operator` / `dpf-operator-system` |
| Owner label | `lifecycle.opi.nvidia.com/owner=opi-nvidia-dpf-adapter` |

Safety:

- Chart URLs / Helm args / namespace overrides on the object are rejected
- Upgrade / rollback / uninstall require adapter ownership
- External Helm releases stay `unmanaged` unless
  `lifecycle.opi.nvidia.com/adopt-existing=true` on the exact pin
- Install / Upgrade set `TakeOwnership=true` so lab-seeded DPF CRDs
  (chicken-egg watch surface) are adopted; without this Helm fails with
  `invalid ownership metadata`
- `ClusterHelmClient` remains probe-only: release name `dpf-operator`
  is still refused there (Kind disposable chart path)

```
GOTOOLCHAIN=go1.26.0 go test ./pkg/lifecycle/ -count=1 \
  -run 'TestSDKHelmClient|TestHelmFresh|TestClusterHelmClientRefusesLive'
```
