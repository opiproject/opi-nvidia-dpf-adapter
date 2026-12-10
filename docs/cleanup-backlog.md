# Cleanup backlog

Track leftover hygiene after the NVIDIA-only cleanup pass.
Done earlier (do not re-open without cause):

- Deleted sibling tree `opi-nvidia-dpf-adapter-experiment/`
- Removed AMD enablement from this companion (runtime rejects `amd`)
- Removed Marvell PCI/discovery/CLI from this companion
- Removed OLM install path and `operators.coreos.com` RBAC
- Deleted empty translation scaffold controllers
- Fixed corrupted license headers + `tools/boilerplate.go.txt`
- Rewrote [lcm-ensure-installed.md](lcm-ensure-installed.md)

## Resolved 2026-12 (R4 hygiene)

| Item | Result |
|---|---|
| Kubernetes module claim | `config/versions.yaml` `goModule` is apimachinery; `goModules` lists the other direct 1.36 patches. `TestPinnedVersionsAgree` checks both, plus `temporaryReplaces`. |
| Upstream replaces | Documented as temporary: lifecycle stubs on `bn222/opi-api` until opiproject publishes them; `dpu-api` import path still says openshift. OPI chart fields stay `patchState: unmerged` (PR #8). |
| `ClusterHelmClient` comments | Probe-only. Production wiring is `SDKHelmClient`. |
| `DSCReady` | Examples are `DPFReady` only. |
| Kubebuilder `TODO(user)` | Removed from `cmd/main.go`, `config/manager/manager.yaml`, and the e2e suite. |
| `service-chain-direct-children.yaml` | Deleted. The SFC sample says not to apply children by hand. |
| `docs/lcm-helm-mutation.md` | Folded into [lcm-helm-client.md](lcm-helm-client.md) and deleted. |
| Normative docs | [api-versions.md](api-versions.md), [lcm-helm-client.md](lcm-helm-client.md), [lcm-preflight-deps.md](lcm-preflight-deps.md), [hybrid-integration-design.md](hybrid-integration-design.md), and `config/versions.yaml` no longer cite a lab diary. Developer runbooks under `docs/hardware/` and `docs/user-guide-milestones.md` stay. |
| In-code lab notes | Comments state the product rule. Test object names are `bf3-worker` / `worker-a` / `bf3-0`. |
| Module path | Stays `github.com/sknrao/opi-nvidia-dpf-adapter` until the repository moves. Do not rewrite imports ahead of that move. |
| `scripts/debug/u4-ready-only.patch` | Kept until dpu-operator PR #9 merges. [scripts/debug/README.md](../scripts/debug/README.md) says it is not a release artifact. |
| `.dockerignore` / mappings | Fixed earlier (`!config/mappings/**` + `make check-docker-context`). |
| k3s `control-plane=true` | `scripts/platform/install-kamaji.sh` labels nodes. |
| VSP network-function RPCs | Always `Unimplemented`. |

## Explicit non-goals

- Do not invent AMD/Marvell support back into this repo
- Do not strip OPI upstream fixture enums to fake a NVIDIA-only CRD
- Keep `strip-bf-kubelet-config` as break-glass until Kamaji/BFB skew is gone; H3 primary path is the DPUFlavor on-BF timer
- Keep Intel/Marvell text in the TSC proposal; those are Path A in core `dpu-operator`
- Keep BF2 observe coverage while that regression is still in the suite
