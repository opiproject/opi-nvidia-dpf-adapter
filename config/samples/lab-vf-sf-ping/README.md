# Lab: host VF ↔ DPU SF ping pair

## Goal

Prove dataplane: host pod `net1` (VF) ↔ DPU pod `net1` (SF), not flannel/OOB.

## What went wrong on dh5 (Multus) — read this first

Host **k3s does support Multus + SR-IOV**. The failure was **how Multus was wired**, not a k3s limitation.

### Root causes (in order)

1. **Multus was already broken for days** (`CrashLoopBackOff`) with
   `too many open files` (inotify) and `clusterNetwork` pointing at
   **podman** (`87-podman-bridge.conflist`) instead of **flannel**.
2. **NAD CRD ≠ Multus working.** OPI created `NetworkAttachmentDefinition`
   objects; that does not mean kubelet invokes Multus for secondary NICs.
3. **k3s CNI dir ≠ `/etc/cni/net.d`.**  
   - Thick Multus DS mounts **`/etc/cni/net.d`**.  
   - k3s kubelet loads CNI from  
     **`/var/lib/rancher/k3s/agent/etc/cni/net.d/`**.  
   Editing only `/etc/cni/net.d/00-multus.conf` does not change what k3s uses.
4. **Putting `00-multus.conflist` into the k3s CNI dir without
   `multus-shim` in `/var/lib/rancher/k3s/data/cni/`** made the node
   **NotReady** (`cni plugin not initialized` /
   `failed to find plugin "multus-shim"`).

### Recovery that worked

```bash
# Restore flannel-only primary CNI
mv /var/lib/rancher/k3s/agent/etc/cni/net.d/00-multus.conflist \
   /var/lib/rancher/k3s/agent/etc/cni/net.d/00-multus.conflist.bak
systemctl restart k3s
# wait until: kubectl get node → Ready
```

### Correct Multus-on-k3s (automated)

```bash
# On dh5 as root, after git pull:
make lab-fix-multus-k3s
# if node NotReady, script auto-rollbacks; or:
# make lab-fix-multus-k3s   # then: bash ./hack/lab-fix-multus-k3s.sh rollback
```

Script order: inotify → flannel for thick Multus → Multus Ready →
**copy `multus-shim`+`sriov` into k3s `data/cni` FIRST** → write
`00-multus.conflist` → restart k3s → require node Ready (else rollback).

Then clean `ping-host`:

```bash
kubectl delete pod ping-host -n default --ignore-not-found
kubectl apply -f config/samples/lab-vf-sf-ping/03-ping-host.yaml
kubectl exec ping-host -n default -- ip -br link   # want net1
```

## Phases

```bash
PHASE=1 make lab-vf-sf-ping   # host SR-IOV device plugin + sriov CNI + NAD
# Phase 2: prefer Multus when fixed; else manual netns move (see hack comments)
PHASE=3 make lab-vf-sf-ping   # ping-dpu on tenant (mybrsfc SF)
PHASE=4 make lab-vf-sf-ping   # DPUServiceInterface pf0vf10
```

## Related docs

- SFC / HBN gate: `docs/user-guide-milestone-03-create.md` Step 9
- Script: `hack/lab-vf-sf-ping.sh`
