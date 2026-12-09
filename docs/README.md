# Docs

**Hardware entry point:** [user-guide-milestones.md](user-guide-milestones.md).

| Step | Command | What it proves |
|---|---|---|
| Prepare | `make platform-prepare` | cert-manager, Argo, NFD, Multus, whereabouts |
| Bring-up | `make hardware-bringup` | DPF + Kamaji + daemon-created host DPU → Ready |
| Parity | `make verify-parity` | Ready bounce, default chain, OPI CNI attach, SFC |
| Host↔DPU ping | `make verify-host-dpu-ping` | Host VF ↔ DPUService SF ping (optional smoke) |
| Release | `make release VERSION=vX.Y.Z` | Multi-arch Quay image + `dist/install.yaml` ([release.md](release.md)) |

Do **not** hand-apply `dataprocessingunit-bf3-hardware.yaml` on that path — `dpu-daemon` creates the host CR. Do **not** use `make verify-vf-sf-ping-legacy` as the entry point (legacy phased script).

| Doc | What it covers |
|---|---|
| [user-guide-milestones.md](user-guide-milestones.md) | **Run this.** Fresh hardware bring-up on dh5 |
| [configuration.md](configuration.md) | What you change per site, and what you leave alone |
| [adapter-overview.md](adapter-overview.md) | **What the adapter is**, lifecycle, OPI integration, roadmap (TSC) |
| [user-guide-teardown.md](user-guide-teardown.md) | Teardown: OPI workload / adapter undeploy / reset levels |
| [hybrid-integration-design.md](hybrid-integration-design.md) | Implementation contract (versions, install, status, uninstall) |
| [mapping-spec.md](mapping-spec.md) | FieldMapping YAML rules |
| [vsp.md](vsp.md) | BlueField VSP, annotations, gRPC handshake |
| [api-versions.md](api-versions.md) | Pinned OPI / DPF / Kubernetes versions |
| [lcm-ensure-installed.md](lcm-ensure-installed.md) | LCM EnsureInstalled flow |
| [lcm-helm-client.md](lcm-helm-client.md) | Helm observe / adopt contract |
| [lcm-preflight-deps.md](lcm-preflight-deps.md) | cert-manager / Argo CD / Multus / Kamaji / k8s gates |
| [hardware/h1-dh5-smoke.md](hardware/h1-dh5-smoke.md) | H1: LCM Kamaji + DPUCluster adopt / cold-path smoke |
| [lcm-version-pin.md](lcm-version-pin.md) | Support window `[v26.4.0, v27.0.0)` |
| [hardware/](hardware/) | dh5 notes and the older M1–M3 write-ups. Not the entry point |
| [release.md](release.md) | Publish image to Quay + install YAML (`make release`) |
| [public-readiness-checklist.md](public-readiness-checklist.md) | Before public NVIDIA claim |
| [cleanup-backlog.md](cleanup-backlog.md) | Remaining hygiene after NVIDIA-only cleanup |

Samples for host↔DPU ping: `config/samples/vf-sf-ping/` (consumed by `verify-host-dpu-ping`).  
Paste logs (not the user guides): `working-directory/GOAL-0{1,2,3}-*.md`.
