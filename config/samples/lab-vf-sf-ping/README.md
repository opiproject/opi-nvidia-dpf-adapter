# Lab: host VF ↔ DPU SF ping pair

## Goal

Prove dataplane: host pod `net1` (VF via **Multus + SR-IOV**) ↔ DPU pod
`net1` (SF). No manual `ip netns` moves when Multus is healthy.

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
make lab-fix-multus-k3s       # careful Multus
# ping-host via 03-ping-host.yaml (Multus)
PHASE=3 make lab-vf-sf-ping   # ping-dpu SF
PHASE=4 make lab-vf-sf-ping   # pf0vf10 DPUServiceInterface
```
