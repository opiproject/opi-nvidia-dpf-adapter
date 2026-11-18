# V1 — unit and conformance coverage

Gap list for closed adapter items. `make test` runs `go list ./... | grep -v /e2e`,
which includes `test/conformance`. CI (`.github/workflows/test.yml`) runs `make test`.
Lab-only gates (A10, H3 timer on card, B8, C7) stay out of V1.

| Item | Acceptance (tests) | Coverage |
|---|---|---|
| H1 Kamaji / DPUCluster | EnsureKamaji phases, control-plane label only on sole-node or already-CP, EnsureDPUCluster, DPFOperatorConfig enables Kamaji | `pkg/lifecycle/kamaji_ensure_test.go`, `dpucluster_ensure_test.go`, `dpf_operator_config_test.go` |
| H2 DefaultBFBURL | Pin and VSP path use `DefaultBFBURL` | `pkg/lifecycle/config_test.go`, `vsp_daemonset_test.go` |
| H3 DPUFlavor kubelet strip | Mapping + lab sample stamp strip script/timer; host BlueField DPU emit those `configFiles` | `pkg/mapping/h3_kubelet_strip_test.go`, `dpu_crd_schema_test.go`; conformance `DataProcessingUnit → DPU/DPUDevice/DPUFlavor/BFB` (`wantConfigFilePaths`) |
| B7 NF RPCs | Create/DeleteNetworkFunction → `codes.Unimplemented`; doc contract | `pkg/vsp/nf_unimplemented_test.go`; conformance dimensions |
| A1–A9, B1–B6, C1–C6 | Mapping / translation / dataplane / labeler unit tests already on `make test` | `pkg/mapping`, `pkg/translation`, `pkg/dataplane`, `pkg/nodelabel`, `test/conformance` |
| A10 / B8 / C7 | Fresh install, attach lab, SFC lab | Not V1 — `hack/lab-verify-detection.sh`, `lab-verify-vf-attach.sh`, `lab-verify-sfc-chain.sh` (V2) |
| H3 timer live on BF | Reflash / observe timer | Lab only; break-glass `make lab-strip-bf-kubelet-config` |

Conformance mapping rows today: ServiceFunctionChain → DPF graph; DataProcessingUnit → DPU/DPUDevice/DPUFlavor/BFB (including H3 `configFiles` paths).
