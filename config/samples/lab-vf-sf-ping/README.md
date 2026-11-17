# Lab samples: host VF ↔ DPU SF ping

**How to run:** `make lab-milestone-02-ping` after a green
`make lab-verify-parity`. Steps:
[`docs/user-guide-lab-milestones.md`](../../../docs/user-guide-lab-milestones.md).

Do **not** run `make lab-vf-sf-ping` as the lab entry point (legacy phased
script). Do **not** add manual `ovs-ofctl … actions=NORMAL` on the happy path.

## What these manifests are

| File | Role |
|---|---|
| `01` / Multus helm | Host Multus (also via `make lab-fix-multus-k3s`) |
| `02` / `03` | Host NAD + `ping-host` pod (VF10) |
| `04a` | Tenant NAD `mybrsfc-lab` (no nv-ipam) |
| `05` | `DPUServiceInterface` VF representor `pf0vf10-rep` |
| `07` / chart `ping-sf` | `DPUService` + service SF interface |
| `08` | `DPUServiceChain` `vf10-to-ping-sf` |
| `06` | Optional VF→HBN chain (not required for milestone 2) |

**dh5:** PASS — Multus host VF + `DPUService` `ping-sf` + chain under
`fail_mode=secure` (sfc-controller programs flows).

Topology: [`docs/lab/lab-network-topology-dh5.md`](../../../docs/lab/lab-network-topology-dh5.md).

## Chart push (before milestone 2)

```bash
docker login -u sknrao
helm registry login registry-1.docker.io -u sknrao
REGISTRY=docker.io/sknrao make lab-push-ping-sf-chart
```

`07-ping-sf-dpuservice.yaml` uses `oci://registry-1.docker.io/sknrao` /
`ping-sf` / `0.1.0`.

## Why not a raw Multus `ping-dpu`?

sfc-controller only chains **`DPUServiceInterface`** labels. A naked pod SF
on `br-sfc` is not a chain endpoint. Early lab demos used `fail_mode=standalone`
+ `actions=NORMAL`; that is obsolete for the milestone-2 path.

## Multus on k3s

Use `make lab-fix-multus-k3s` /
[`docs/lab/lab-multus-k3s.md`](../../../docs/lab/lab-multus-k3s.md). Do not install
thick `multus-shim` under `/etc/cni/net.d` on k3s.
