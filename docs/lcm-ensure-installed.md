# EnsureInstalled (LCM)

Contract for how this NVIDIA companion installs and pins **DPF** when
`DpuOperatorConfig` selects `vendor: nvidia`. Design context:
[hybrid-integration-design.md](hybrid-integration-design.md). Helm details:
[lcm-helm-client.md](lcm-helm-client.md). Pins: [lcm-version-pin.md](lcm-version-pin.md)
and `config/versions.yaml`.

## Flow

```
ParseIntent → RunPreflight → CheckDependencies → Installer.Ensure → EvaluatePolicy → AssessReadiness
```

| Unit | Package | Role |
|---|---|---|
| Intent | `pkg/lifecycle/intent.go` | `spec.vendor` wins over annotation; only `nvidia` is allowed |
| Preflight | `pkg/lifecycle/preflight.go` | empty vendor → skip; unknown → `UnknownVendor` |
| Dependencies | `pkg/lifecycle/dependency_checker.go` | k8s minor, cert-manager, Argo, Multus (NVIDIA) |
| Installer | `pkg/lifecycle/helm_client.go` + `sdk_helm_client.go` | Helm install/adopt of pinned DPF chart via `SDKHelmClient` |
| Detect fallback | `pkg/lifecycle/installer.go` | REST-map probe when Helm is not wired (tests) |
| Policy | `pkg/lifecycle/policy.go` / `version.go` | skew window `[v26.4.0, v27.0.0)` |
| Readiness | `pkg/lifecycle/readiness.go` | in-memory `Ready` flag — **not** condition type `Ready` |

Production wiring (`cmd/main.go`) injects `SDKHelmClient`. There is **no** OLM
install path in this companion.

## Conditions (do not write `Ready`)

The LCM owns vendor-scoped conditions on `DpuOperatorConfig` (for example
`VendorOperatorSupported`, `VendorOperatorReady`). Condition type `Ready`
belongs to the per-node dpu-operator daemon.

## Local gates

```bash
go test ./pkg/lifecycle/ -count=1
go test ./pkg/lifecycle/ -count=1 -run 'TestReconcileCallsEnsureInstalled|TestParseIntent|TestEnsureInstalled'
make verify-api
```

## Lab

Use the milestone guides (M1 bring-up on **dh5**). Historical dh2 command pastes
belong under `working-directory/`, not in this contract.
