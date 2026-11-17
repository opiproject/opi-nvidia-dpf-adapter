# Docs

**Lab entry point:** [user-guide-lab-milestones.md](user-guide-lab-milestones.md).

| Step | Command | What it proves |
|---|---|---|
| Prepare | `make lab-prepare-cluster` | cert-manager, Argo, NFD, Multus, whereabouts |
| Milestone 1 | `make lab-milestone-01-cluster` | DPF + Kamaji + daemon-created host DPU → Ready |
| Parity (new flow) | `make lab-verify-parity` | Ready bounce, default chain, OPI CNI attach, SFC |
| Milestone 2 | `make lab-milestone-02-ping` | Host VF ↔ DPUService SF ping (optional smoke) |

Do **not** hand-apply `dataprocessingunit-bf3-lab.yaml` on that path — `dpu-daemon` creates the host CR. Do **not** use `make lab-vf-sf-ping` as the entry point (legacy phased script).

| Doc | What it covers |
|---|---|
| [user-guide-lab-milestones.md](user-guide-lab-milestones.md) | **Run this.** Fresh lab on dh5 |
| [adapter-overview.md](adapter-overview.md) | **What the adapter is**, lifecycle, OPI integration, roadmap (TSC) |
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | Historical reference: LCM bring-up details |
| [user-guide-milestone-02-observe.md](user-guide-milestone-02-observe.md) | Historical reference: Observe VSP + inventory |
| [user-guide-milestone-03-create.md](user-guide-milestone-03-create.md) | Historical reference: Create / Ready / OPERATIONAL |
| [user-guide-teardown.md](user-guide-teardown.md) | Teardown: OPI workload / adapter undeploy / lab reset levels |
| [hybrid-integration-design.md](hybrid-integration-design.md) | Implementation contract (versions, install, status, uninstall) |
| [mapping-spec.md](mapping-spec.md) | FieldMapping YAML rules |
| [vsp.md](vsp.md) | BlueField VSP, annotations, gRPC handshake |
| [api-versions.md](api-versions.md) | Pinned OPI / DPF / Kubernetes versions |
| [lcm-ensure-installed.md](lcm-ensure-installed.md) | LCM EnsureInstalled flow |
| [lcm-helm-client.md](lcm-helm-client.md) | Helm observe / adopt contract |
| [lcm-preflight-deps.md](lcm-preflight-deps.md) | cert-manager / Argo CD / Multus / Kamaji / k8s gates |
| [lcm-version-pin.md](lcm-version-pin.md) | Support window `[v26.4.0, v27.0.0)` |
| [lab-multus-k3s.md](lab-multus-k3s.md) | Cluster prereq: Multus on k3s (`rke2-multus`) |
| [lab-network-topology-dh5.md](lab-network-topology-dh5.md) | dh5 OOB vs dataplane + VF↔SF ping path |
| [lab-cluster-state.md](lab-cluster-state.md) | What to keep for host + DPU k8s inventory |
| [lab-cluster-inventory-dh5.md](lab-cluster-inventory-dh5.md) | Snapshot of dh5 host + tenant state (dated) |
| [public-readiness-checklist.md](public-readiness-checklist.md) | Before public NVIDIA claim |
| [cleanup-backlog.md](cleanup-backlog.md) | Remaining hygiene after NVIDIA-only cleanup |

Lab samples for milestone 2: `config/samples/lab-vf-sf-ping/` (consumed by `lab-milestone-02-ping`).  
Lab paste logs (not the user guides): `working-directory/GOAL-0{1,2,3}-*.md`.
