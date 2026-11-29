# V3 — upstream e2e inventory (BlueField-3)

Source: `dpu-operator/e2e_test/e2e_test.go`. Prefer lab coverage under V2
(`lab-verify-*`) over re-running the same scenario as upstream `e2e_test` on
the live card.

**Status:** closed 2026-11-29 (dh5). C7 checked off; rows marked below.

| Upstream case | Disposition | Lab / NVIDIA note (2026-11-29) |
|---|---|---|
| Webhook: invalid name, create, update | **Skip** | Mutates live `DpuOperatorConfig`. Covered by unit/Kind elsewhere. |
| Host workload pods start | **Record** | `lab-verify-vf-attach` / A10 detection — pods Ready on `openshift.io/dpu`. |
| Traffic between pods | **Record** | B8 `lab-verify-vf-attach` net1 ping; C7 pod↔pod through SFC. |
| SFC creates network function | **Record (chart variant)** | C7 `parity-fw` Helm chart. Do **not** force upstream image NF on BlueField. |
| Pod to pod through function | **Record** | C7 while SFC replaced default chain. |
| Pod to function | **Record** | C7 host pod → function (`br-fw` / `net0`, `10.56.217.254`). |
| Function to external | **Record** | C7 from tenant function pod. |
| Pod to external | **Record** | B8 + C7 (host pod reachability; not `-I net1` NAT to public IP). |
| Network function deleted | **Record** | C7: SFC delete removes `parity-fw`, restores `opi-default-<dpu>`. |
| More SFCs / resources | **Record (VF exhaustion)** | B8: one pod past `openshift.io/dpu` allocatable stays Pending. Extra *SFC* count not separately forced. |

## NVIDIA variants (recorded)

- Network function delivery: **Helm chart** `parity-fw` 0.1.0
  (`oci://registry-1.docker.io/sknrao`, `make lab-push-parity-fw-chart`) vs
  upstream **image** NF (not run on BlueField).
- SFC NAD: `SFC_NAD=dpf-operator-system/mybrsfc-lab` on the **tenant** API
  (stock `mybrsfc` has no usable IPAM pool).
- OPI `ServiceFunctionChain` and emitted DPF children live in
  **`dpf-operator-system`** (same namespace as host VFs and `p0`). An SFC in
  `default` left `DPUServiceChain` `ServiceChainSetReady=False`.
- Operator Ready semantics: lab daemon image may still carry
  `hack/lab-u4-ready-only.patch` until upstream U4 (PR 9) merges.

## Exit criteria

1. [x] C7 checked off (2026-11-29 `lab-verify-sfc-chain` FAILED=0).
2. [x] Inventory rows marked Skip / Record with date and cluster note.
3. [x] NVIDIA variants called out above and in the parity tracker under V3.

No separate live run of upstream `e2e_test` on dh5 was required for this close.
