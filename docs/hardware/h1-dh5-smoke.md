# H1 dh5 smoke — adopt Kamaji / cold path

Hands-off path: hardware overlay sets `--ensure-dpu-cluster` with VIP `172.22.1.200`
and bridge `br-dpu`. LCM installs or adopts pinned Kamaji, then creates
`dpu-cluster-1`.

## Adopt path (no reflash)

Use when Kamaji is already on dh5 (typical after milestone-01).

1. Deploy an adapter image that includes H1 + hardware overlay flags.
2. Confirm the manager args include `--ensure-dpu-cluster`, VIP, and bridge.
3. Expect Helm release `kamaji` in `kamaji-system` **unchanged** if already
   present (owned at pin, or unmanaged with usable CRD — no second fight).
4. Expect `DPUCluster` `dpf-operator-system/dpu-cluster-1` present with
   ownerRef to `DpuOperatorConfig` (create or adopt).
5. Conditions:

```bash
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\t"}{.message}{"\n"}{end}'
helm -n kamaji-system status kamaji
kubectl -n dpf-operator-system get dpucluster dpu-cluster-1 -o wide
```

Want `VendorDPUClusterReady` progressing to `True/Ready` when
`status.phase=Ready`, and no Helm upgrade storm in manager logs.

## Cold path (full H1 acceptance)

After teardown that removes Kamaji (or a fresh prep without `make platform-kamaji`):

1. `make bringup-pre-create` (no longer runs `platform-kamaji` or applies the
   sample DPUCluster YAML).
2. Wait until `DPUCluster` Ready and VIP on `br-dpu`.
3. Confirm LCM installed chart `1.4.0` / image pin from `config/versions.yaml`.

Break-glass remains `make platform-kamaji` + `config/samples/dpucluster-kamaji-hardware.yaml`.

## After join (H3)

Greenfield Create with the lab/mapping DPUFlavor drops
`opi-strip-kubelet-1.35.timer` on the BF, so the Kamaji 1.35-field skew is
stripped without host SSH. Cards flashed before H3 still need a reflash
with the updated flavor, or break-glass:

```bash
DPU_HOST=<oob> DPU_PASS=… make strip-bf-kubelet-config
```
