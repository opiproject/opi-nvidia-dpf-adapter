# Docs

**End users:** [install.md](install.md) — dpu-operator + `NvidiaDpfAdapterImage` +
`DpuOperatorConfig` (do not `make deploy` this tree).

**Developers:** [developer-workflow.md](developer-workflow.md)
(scripts per step + site-specific parameters).

| Step | Command | Primary script(s) |
|---|---|---|
| Prepare | `make platform-prepare` | `scripts/platform/prepare-cluster.sh` (+ whereabouts, Multus) |
| Operator images | `make operator-build-push` | `scripts/bringup/build-push-dpu-operator.sh` |
| Adapter build | `make adapter-build-push` | Makefile `docker-build` / `docker-push` |
| Adapter deploy | `make adapter-deploy` | Makefile `deploy` + `config/overlays/hardware/` |
| Bring-up | `make hardware-bringup` | `scripts/bringup/hardware-bringup.sh` (+ pre-create, …) |
| Parity | `make verify-parity` | `scripts/e2e/verify-parity.sh` → detection / vf-attach / sfc-chain |
| Host↔DPU ping | `make verify-host-dpu-ping` | `scripts/e2e/verify-host-dpu-ping.sh` |
| Release | `make release VERSION=vX.Y.Z` | `scripts/release/publish-image.sh` + `publish-manifests.sh` |

`adapter-build-push` = test publish. `make release` = public Quay publish.

Do **not** hand-apply `dataprocessingunit-bf3-hardware.yaml` on the bring-up path — `dpu-daemon` creates the host CR.

| Doc | What it covers |
|---|---|
| [install.md](install.md) | **End users.** Prereqs → operator → config → attach → SFC → teardown |
| [developer-workflow.md](developer-workflow.md) | **Developers.** Ordered steps, scripts, parameters |
| [public-repo-hygiene.md](public-repo-hygiene.md) | What must not be committed; CI check |
| [user-guide-milestones.md](user-guide-milestones.md) | dh5 paste runbook (detailed) |
| [configuration.md](configuration.md) | What you change per site, and what you leave alone |
| [release.md](release.md) | Public Quay publish (`make release`) |
| [adapter-overview.md](adapter-overview.md) | What the adapter is, lifecycle, roadmap (TSC) |
| [user-guide-teardown.md](user-guide-teardown.md) | Teardown / reset levels |
| [hybrid-integration-design.md](hybrid-integration-design.md) | Implementation contract |
| [mapping-spec.md](mapping-spec.md) | FieldMapping YAML rules |
| [vsp.md](vsp.md) | BlueField VSP, annotations, gRPC handshake |
| [api-versions.md](api-versions.md) | Pinned OPI / DPF / Kubernetes versions |
| [lcm-ensure-installed.md](lcm-ensure-installed.md) | LCM EnsureInstalled flow |
| [lcm-helm-client.md](lcm-helm-client.md) | Helm observe / adopt contract |
| [lcm-preflight-deps.md](lcm-preflight-deps.md) | cert-manager / Argo CD / Multus / Kamaji / k8s gates |
| [hardware/h1-dh5-smoke.md](hardware/h1-dh5-smoke.md) | H1: LCM Kamaji + DPUCluster smoke |
| [lcm-version-pin.md](lcm-version-pin.md) | Support window `[v26.4.0, v27.0.0)` |
| [hardware/](hardware/) | dh5 notes and older M1–M3 write-ups |
| [public-readiness-checklist.md](public-readiness-checklist.md) | Before public NVIDIA claim |
| [cleanup-backlog.md](cleanup-backlog.md) | Remaining hygiene |

Samples for host↔DPU ping: `config/samples/vf-sf-ping/`.
