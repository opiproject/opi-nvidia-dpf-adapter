# Careful recipe: Multus + SR-IOV on lab k3s (dh5)

**Cluster prereq:** install with `make platform-prepare` (or
`make platform-fix-multus`) *before* DPF. Fresh lab:
[user-guide-milestones.md](../user-guide-milestones.md). LCM only checks
the NAD CRD; a late Multus install mid-Create led to CNI circus (NotReady) on
dh5.

**Also** enables: kubelet attaches a host VF as `net1` via Multus + sriov CNI  
(no manual `ip netns` moves) — SR-IOV device plugin stays a later lab step.

**Do not** hand-edit Multus as primary using the thick `multus-shim` +  
`/etc/cni/net.d` approach we tried first — that raced the Multus daemon and  
took `dh5` **NotReady**.

## Why the first attempt failed

| Mistake | Result |
|---|---|
| Assumed NAD CRD ⇒ Multus works | Old Multus DS was CrashLoop / pointed at **podman** |
| Configured Multus under `/etc/cni/net.d` | **k3s** loads CNI from `/var/lib/rancher/k3s/agent/etc/cni/net.d/` |
| Enabled `00-multus` before `multus-shim` was in `/var/lib/rancher/k3s/data/cni` | `cni plugin not initialized` → NotReady |
| Thick Multus as primary (shim → daemon socket) | Node Ready briefly, then NotReady when daemon/CNI raced |

## Official k3s pattern (this recipe)

From [k3s Multus docs](https://docs.k3s.io/networking/multus-ipams):

- Multus is a **multiplexer**; Flannel stays the **cluster/default** network.
- Install Multus so it writes:
  - binaries → `/var/lib/rancher/k3s/data/cni/`
  - config → `/var/lib/rancher/k3s/agent/etc/cni/net.d/`
- Use the **`rke2-multus`** chart via k3s `HelmChart` with those paths set.

SR-IOV is separate: device plugin + `sriov` binary in the same k3s `data/cni` dir  
+ NAD (`host-vf10`).

## One-command lab path

On **dh5** as root (node must already be Ready / flannel-only):

```bash
cd ~/opi-nvidia-dpf-adapter
make platform-fix-multus          # no-op if Multus already healthy
```

If Multus is already Running, the script exits without restarting k3s.
That matters: reinstall + auto-rollback + repeated `systemctl restart k3s`
wedged containerd on dh5 (`Kubelet stopped posting node status`).

First-time install only (or after a real Multus failure):

```bash
FORCE_MULTUS_REINSTALL=1 bash ./scripts/platform/fix-multus-k3s.sh
# only if kubelet did not pick up 00-multus.conflist:
RESTART_K3S=1 FORCE_MULTUS_REINSTALL=1 bash ./scripts/platform/fix-multus-k3s.sh
```

Manual rollback (never automatic):

```bash
bash ./scripts/platform/fix-multus-k3s.sh rollback
```

## Manual outline (what the script does)

1. **Preconditions:** node Ready; `10-flannel.conflist` in k3s CNI dir;  
   Phase-1 SR-IOV device plugin still present (`nvidia.com/mlnx_sriov`).
2. **Remove broken Multus** (`kube-multus-ds` / old `/etc/cni/net.d/00-multus*`).
3. **Apply** `config/samples/vf-sf-ping/multus-k3s-helmchart.yaml`  
   (`HelmChart` → `rke2-multus` with k3s `confDir` / `binDir` / `kubeconfig`).
4. Wait for Multus pods Ready; confirm k3s CNI dir has Multus config;  
   `multus` binary in `/var/lib/rancher/k3s/data/cni/`.
5. **Copy `sriov`** into `/var/lib/rancher/k3s/data/cni/` (from `/opt/cni/bin`  
   after Phase 1).
6. **Watch node Ready ≥2 minutes** while creating a smoke pod with  
   `host-vf10` annotation; auto-rollback if NotReady.
7. **ping-host** via `03-ping-host.yaml` (Multus + `nvidia.com/mlnx_sriov`).

## Success criteria

- `kubectl get node` → Ready (stable).
- `ping-host` Events include Multus `AddedInterface` for `net1`.
- `kubectl exec ping-host -- ip -br link` shows `net1`.
- Host has no `enp13s0f0v10` (VF moved by sriov CNI).

## References

- https://docs.k3s.io/networking/multus-ipams  
- `config/samples/vf-sf-ping/`  
- `scripts/platform/fix-multus-k3s.sh`
