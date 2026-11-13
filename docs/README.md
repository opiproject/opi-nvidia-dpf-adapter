# Docs

**Run in order:** Milestone 1 → 2 → 3. Do not start Create before Observe PASS.

| Doc | What it covers |
|---|---|
| [adapter-overview.md](adapter-overview.md) | **What the adapter is**, lifecycle, OPI integration, roadmap (TSC) |
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | **M1:** bring up `dpf-operator` via OPI LCM |
| [user-guide-milestone-02-observe.md](user-guide-milestone-02-observe.md) | **M2:** Observe VSP + inventory (**before** Create) |
| [user-guide-milestone-03-create.md](user-guide-milestone-03-create.md) | **M3:** Create → DPF Ready + OPERATIONAL (Kamaji) |
| [user-guide-teardown.md](user-guide-teardown.md) | **Teardown:** OPI workload / adapter undeploy / lab reset levels |
| [hybrid-integration-design.md](hybrid-integration-design.md) | Implementation contract (versions, install, status, uninstall) |
| [mapping-spec.md](mapping-spec.md) | FieldMapping YAML rules |
| [vsp.md](vsp.md) | BlueField VSP, annotations, gRPC handshake |
| [api-versions.md](api-versions.md) | Pinned OPI / DPF / Kubernetes versions |
| [lcm-ensure-installed.md](lcm-ensure-installed.md) | LCM EnsureInstalled flow |
| [lcm-helm-client.md](lcm-helm-client.md) | Helm observe / adopt contract |
| [lcm-preflight-deps.md](lcm-preflight-deps.md) | cert-manager / Argo CD / Kamaji / k8s gates |
| [lcm-version-pin.md](lcm-version-pin.md) | Support window `[v26.4.0, v27.0.0)` |
| [cleanup-backlog.md](cleanup-backlog.md) | Remaining hygiene after NVIDIA-only cleanup |

Lab paste logs (not the user guides): `working-directory/GOAL-0{1,2,3}-*.md`.
