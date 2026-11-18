# V3 — upstream e2e inventory (BlueField-3)

Plan only until C7 closes. Do not run this suite on dh5 yet.
Source: `dpu-operator/e2e_test/e2e_test.go`. Prefer lab coverage already
recorded under V2 (`lab-verify-*`) over re-running the same scenario.

| Upstream case | Plan | Lab / NVIDIA note |
|---|---|---|
| Webhook: invalid name, create, update | **Do not run on dh5.** Creates/updates live `DpuOperatorConfig`. | Skip; use unit/Kind coverage elsewhere. |
| Host workload pods start | Already covered. | Passed as `parity-a` / `parity-b` in `lab-verify-vf-attach` / former parity session. Record, do not re-run for V3. |
| Traffic between pods | Covered by `lab-verify-vf-attach` (net1 ping) once that script passes. | Milestone 2 remains host↔DPU ping. |
| SFC creates network function | Chart path is in `lab-verify-sfc-chain`. | Upstream uses an image — **record chart variant**; do not force image NF onto BlueField. |
| Pod to pod through function | In `lab-verify-sfc-chain` while the SFC has replaced the default chain. | Needs a chart that forwards. The default `CHART_REPO` is a placeholder. |
| Pod to function | In `lab-verify-sfc-chain`, from the host pod to the tenant function `net0`. | Needs `TENANT_KUBECONFIG` and a running function pod. |
| Function to external | In `lab-verify-sfc-chain`, from the tenant function pod. | Same requirement. |
| Pod to external | In `lab-verify-vf-attach`, and again in `lab-verify-sfc-chain` while the SFC is applied. | The second ping is the path through the function. |
| Network function deleted | Chart path covered. | SFC delete restores default chain in `lab-verify-sfc-chain`. |
| More SFCs than resources | **Run only when B8 is in scope.** | Creates an extra chain then deletes one; needs attach path healthy. |

## NVIDIA variants to record (not invent on the card)

- Network function delivery: **Helm chart** (adapter mapping) vs upstream **image**.
- SFC NAD: lab may need `SFC_NAD=dpf-operator-system/mybrsfc-lab` when stock `mybrsfc` has no IPAM.
- Operator Ready semantics: lab image may carry `hack/lab-u4-ready-only.patch` until upstream U4 lands.

## Exit criteria for a later live V3 run

1. C7 checked off (phase C script pass on a Ready card).
2. Inventory rows marked Run / Record / Skip with date and cluster note.
3. Any forced NVIDIA variant called out in the parity tracker under V3.
