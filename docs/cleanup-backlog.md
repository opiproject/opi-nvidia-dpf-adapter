# Cleanup backlog

Track leftover hygiene after the 2026-11 NVIDIA-only cleanup pass.
Done in that pass (do not re-open without cause):

- Deleted sibling tree `opi-nvidia-dpf-adapter-experiment/`
- Removed AMD enablement from this companion (runtime rejects `amd`)
- Removed Marvell PCI/discovery/CLI from this companion
- Removed OLM install path and `operators.coreos.com` RBAC
- Deleted empty translation scaffold controllers
- Fixed corrupted `10|Unless` license headers + `hack/boilerplate.go.txt`
- Rewrote [lcm-ensure-installed.md](lcm-ensure-installed.md); corrected Kamaji #1084 wording

## Still pending

### Medium

| Item | Why | Suggested action |
|---|---|---|
| `ClusterHelmClient` + probe chart path | Not production (`SDKHelmClient` is); comment still says “production wiring” in places | Move to test-only or delete; keep `test/e2e/helm_probe_test.go` working or drop probe e2e |
| `docs/lcm-helm-mutation.md` | Overlaps [lcm-helm-client.md](lcm-helm-client.md); not in docs index | Merge then delete |
| Schema text `DSCReady` in `config/mappings/fieldmapping.schema.json` | Multi-vendor leftover | Rewrite examples to `DPFReady` only |
| VSP gRPC `SetNumVfs` | Observe-only (echo / checkCount; no `sriov_numvfs` write) | Keep documented in [vsp.md](vsp.md); do not write sysfs |
| dh2-heavy normative docs | Pins and contracts still cite dh2 paste logs | Trim [api-versions.md](api-versions.md), [lcm-helm-client.md](lcm-helm-client.md), [lcm-preflight-deps.md](lcm-preflight-deps.md), [hybrid-integration-design.md](hybrid-integration-design.md), `config/versions.yaml` comments; archive pastes under `working-directory/` |
| `go.mod` vs `versions.yaml` k8s module pins | Mixed `v0.36.0` / `v0.36.5` vs single `goModule` claim | List modules separately or align versions |
| `.dockerignore` vs `/mappings` | Hit twice on dh5 — Dockerfile COPY needs mappings | Fixed `!config/mappings/**` + `make check-docker-context` gate before `docker-build` |
| k3s missing `control-plane=true` | Known; caught again before Kamaji | `hack/lab-install-kamaji.sh` now labels nodes |

### Done since the NVIDIA-only pass (do not re-open)

| Item | Result |
|---|---|
| VSP `CreateNetworkFunction` / `DeleteNetworkFunction` | Always `Unimplemented` (B7); SFC→DPUService owns NFs |
| SFC lab gate | dh5 PASS (`VERIFY_ONLY=1 make lab-verify-sfc`) |
| Host Multus + SR-IOV + VF↔SF ping | dh5 PASS via `lab-milestone-02-ping` (`ping-sf` + chain, `fail_mode=secure`) |
| Daemon-created host DPU + parity | dh5 PASS (`lab-milestone-01-cluster` + `lab-verify-parity`) |
| whereabouts + dpu-daemon CNI mounts | Wired into `lab-prepare-cluster` / milestone 1 / verify-parity |

### Low

| Item | Suggested action |
|---|---|
| `config/samples/service-chain-direct-children.yaml` | Delete or assert in a test |
| Kubebuilder `TODO(user)` in `cmd/main.go`, `config/manager/manager.yaml`, e2e suite | Resolve or delete |
| Copyright “Kartikey Gupta” vs module `github.com/sknrao/...` | Ownership decision; normalize headers/`PROJECT`/schema `$id` together |
| BF2 / dh2 Observe sample | Keep only if BF2 Observe remains a supported regression |
| OPI CRD fixture still enums `nvidia\|amd` | Leave until upstream OPI drops `amd`; companion already rejects `amd` |
| TSC proposal mentions of Intel/Marvell | Keep — those are Path A in core `dpu-operator`, not this companion |

### Explicit non-goals of further cleanup

- Do not invent AMD/Marvell support back into this repo
- Do not strip OPI upstream fixture enums to fake a NVIDIA-only CRD
- Keep `lab-strip-bf-kubelet-config` as break-glass until Kamaji/BFB skew is gone; H3 primary path is the DPUFlavor on-BF timer
