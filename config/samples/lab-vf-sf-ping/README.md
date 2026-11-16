# LEGACY sample notes

The one-shot for this ping is `make lab-milestone-02-ping`.
Steps and pass checks: `docs/user-guide-lab-milestones.md`.
Do not run `make lab-vf-sf-ping` as the lab entry point.

# Lab: host VF ↔ DPU SF ping pair

## Goal

Prove dataplane: host pod `net1` (VF via **Multus + SR-IOV**) ↔ DPU pod
`net1` (SF). No manual `ip netns` moves when Multus is healthy.

**dh5 status:** PASS — Multus host VF + **DPUService** `ping-sf` + chain
`vf10-to-ping-sf` under `fail_mode=secure` (no manual `NORMAL`).

**Topology (one picture + FAQ):** [`docs/lab-network-topology-dh5.md`](../../../docs/lab-network-topology-dh5.md)
— VF↔representor link type, known MACs, who creates SFs.

## PASS checklist

| Step | Want |
|---|---|
| M1 Multus prereq | `make lab-fix-multus-k3s` → PASS; node Ready |
| Phase 1 | `nvidia.com/mlnx_sriov` allocatable; NAD `host-vf10` |
| Phase 2 | `ping-host` Ready; `net1` = VF MAC (host VF gone from host netns) |
| Phase 3 | `04a` NAD + `ping-dpu` Ready; `net1` UP (not stock `mybrsfc`/nv-ipam) |
| Phase 4 | `pf0vf10-rep` Ready; DPU `ovs-vsctl list-ports br-sfc` has `pf0vf10` + SF (`dpf-id=…/ping-dpu/net1`) |
| IPs | DPU `10.10.10.1/24`, host `10.10.10.2/24` on `net1` |
| L2 lab | `fail_mode=standalone` + `priority=0,actions=NORMAL`; ping OK; FDB learns both MACs |

## Multus on k3s — careful recipe

**Full write-up:** [`docs/lab-multus-k3s.md`](../../../docs/lab-multus-k3s.md)

**Summary:** use official k3s **`rke2-multus`** HelmChart with
`confDir` / `binDir` set to k3s paths — **not** hand-rolled thick
`multus-shim` under `/etc/cni/net.d` (that caused NotReady on dh5).

```bash
# node must be Ready / flannel-only
bash ./hack/lab-fix-multus-k3s.sh rollback   # if unsure
make lab-fix-multus-k3s                       # rke2-multus + Ready watch + VF smoke
kubectl apply -f config/samples/lab-vf-sf-ping/03-ping-host.yaml
kubectl exec ping-host -n default -- ip -br link   # want net1
```

## What went wrong before (do not repeat)

1. NAD CRD ≠ working Multus  
2. Thick Multus configured in `/etc/cni/net.d` while k3s uses  
   `/var/lib/rancher/k3s/agent/etc/cni/net.d/`  
3. Enabled Multus primary without binaries in `/var/lib/rancher/k3s/data/cni`  
4. Thick shim→daemon race → NotReady  

## Phases after Multus is green

```bash
PHASE=1 make lab-vf-sf-ping   # device plugin + sriov CNI + NAD (once)
make lab-fix-multus-k3s       # careful Multus (M1 prereq ideally)
# ping-host via 03-ping-host.yaml (Multus)
PHASE=3 make lab-vf-sf-ping   # mybrsfc-lab NAD (no nv-ipam) + ping-dpu
PHASE=4 make lab-vf-sf-ping   # pf0vf10 DPUServiceInterface
```

### L2 stitch (after both pods have net1 + IPs)

Stock `br-sfc` is `fail_mode=secure` with an empty OF table → drop.
dh5 PASS used lab bridge mode + NORMAL (not a netns hack):

```bash
# on DPU
sudo ovs-vsctl set Bridge br-sfc fail_mode=standalone
sudo ovs-ofctl add-flow br-sfc 'priority=0,actions=NORMAL'
# on host
kubectl exec -it ping-host -n default -- ping -c5 10.10.10.1
# FDB should show host VF MAC 0e:2b:b7:… and ping-dpu 1e:5c:a0:…
```

**Durable (proven on dh5):** `06-vf-to-hbn-chain.yaml` — chain
`vf: pf0vf10` ↔ `service: hbn`. sfc-controller programs `br-sfc`; works with
`fail_mode=secure` (no manual `NORMAL`).

### “DPUService SF side” — what to do

Raw Multus pod `ping-dpu` puts an SF on `br-sfc`, but **sfc-controller
will not chain it**. A chain only matches **`DPUServiceInterface`** labels.
For an SF that must be `interfaceType: service` tied to a **`DPUService`**.

| Step | Object | Purpose |
|---|---|---|
| 1 | **`DPUService`** (needs a **Helm chart** with one DaemonSet) | Runs the app on the DPU; `serviceDaemonSet.resources` includes `nvidia.com/bf_sf: "1"` |
| 2 | **`DPUServiceInterface`** `interfaceType: service` | Declares SF: `serviceID` + `interfaceName` + `network` (e.g. `default/mybrsfc-lab`); **labels** e.g. `app: ping-sf` |
| 3 | Point `DPUService.spec.interfaces` at that interface name | Links service ↔ SF |
| 4 | **`DPUServiceChain`** | Same as `06-vf-to-hbn-chain.yaml` but second port `matchLabels: {app: ping-sf}` |

DPF requires `spec.helmChart` on every `DPUService` — you cannot attach a
naked Pod. Options:

1. **Already done:** chain VF → **HBN** (`06-vf-to-hbn-chain.yaml`) — proves automation.  
2. **Option B (in-tree now):** tiny chart `charts/ping-sf` + `07`/`08` YAMLs — see below.  
3. **Defer:** keep Multus `ping-dpu` + lab `NORMAL` only as a fallback demo.

#### Option B — run it

```bash
# 0) Chart to Docker Hub (user/ping-sf — no nested path)
docker login -u sknrao
helm registry login registry-1.docker.io -u sknrao   # required; docker login alone is not enough
export REGISTRY=docker.io/sknrao
make lab-push-ping-sf-chart
# 07 YAML repoURL: oci://registry-1.docker.io/sknrao

# 1) Tenant NAD (if missing)
kubectl --kubeconfig=/tmp/dpu-cluster.kubeconfig apply \
  -f config/samples/lab-vf-sf-ping/04a-dpu-nad-mybrsfc-lab.yaml

# 2) Host
unset KUBECONFIG
kubectl apply -f config/samples/lab-vf-sf-ping/05-vf-interface.yaml
kubectl apply -f config/samples/lab-vf-sf-ping/07-ping-sf-dpuservice.yaml
kubectl apply -f config/samples/lab-vf-sf-ping/08-vf-to-ping-sf-chain.yaml

kubectl get dpuservice,dpuserviceinterface,dpuservicechain -n default
# want ping-sf / ping-sf-ifc / vf10-to-ping-sf Ready

# 3) DPU: flows under secure; pod has net1
# kubectl --kubeconfig=/tmp/dpu-cluster.kubeconfig get pods -A | grep ping
# ssh DPU: sudo ovs-ofctl dump-flows br-sfc | head
```

### Phase 3 NAD note

Stock `mybrsfc` has nested `ipam.type=nv-ipam` with **no pool** →
sandbox fail. Lab uses `04a-dpu-nad-mybrsfc-lab.yaml` (ovs/dpdk on
`br-sfc`, no IPAM — same shape as `mybrhbn`).
