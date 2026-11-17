# What Kubernetes state to keep (host + DPU)

Use this when documenting lab topology / PASS evidence.  
Collect with:

```bash
cd ~/opi-nvidia-dpf-adapter
unset KUBECONFIG
bash ./hack/lab-collect-cluster-state.sh
# → working-directory/lab-state-<UTC>/
```

Two clusters:

| Cluster | How |
|---|---|
| **Host k3s** | default `kubectl` (no `KUBECONFIG`) |
| **DPU tenant** | `kubectl --kubeconfig=/tmp/dpu-cluster.kubeconfig` |

---

## What is worth keeping in docs

### Always (both clusters)

| Item | Why |
|---|---|
| `kubectl version` + node `VERSION` | Pin (e.g. host `v1.36.4+k3s1`) |
| `get nodes -o wide` | Names, IPs, Ready |
| Node **allocatable** (`mlnx_sriov`, `bf_sf`, …) | Proves device plugins |
| `get ns` | What is installed |
| `get pods -A -o wide` | Workloads + which node |
| `get deploy,ds,sts -A` | Controllers / agents |
| `get svc -A` | How things are reached (ClusterIP / NodePort) |
| `NetworkAttachmentDefinition` list (+ config for lab NADs) | Multus attachments |
| Pods **not** Running | Known gaps |

### Host cluster only (control plane)

| Item | Why |
|---|---|
| OPI: `DpuOperatorConfig`, `VendorProvider` | Adapter Ready |
| DPF: `DPFOperatorConfig`, `DPUCluster`, `DPU`, `DPUFlavor` | Create / Ready |
| `DPUService`, `DPUServiceInterface`, `DPUServiceChain` | HBN + `pf0vf10-rep` + chains |
| Argo `Application`s | Sync health |
| `HelmChart` in `kube-system` (e.g. Multus) | How Multus was installed |
| SR-IOV device-plugin ns / DS | Host VF path |

### DPU tenant only

| Item | Why |
|---|---|
| Pods in `default` (HBN DS, `ping-sf` / legacy `ping-dpu`) | Dataplane consumers |
| NADs (`mybrsfc`, `mybrhbn`, `mybrsfc-lab`) | How pods get SF / OVS |
| `bf_sf` allocatable | SF pool |

### Optional (debug / appendix, not narrative)

| Item | Note |
|---|---|
| Full CRD list | Huge; keep only if comparing installs |
| ConfigMaps / Secret **names** | Never commit secret **data** |
| Events tail | Useful for a failing snap; noisy for PASS docs |
| EndpointSlices | Only if Service routing is the issue |

### Non-Kubernetes (still keep with topology)

| Item | Why |
|---|---|
| Host: `ip -br link`, `bridge link` for `br-dpu` | Matches topology doc |
| DPU: `ovs-vsctl show`, `list-ports br-sfc` / `br-hbn` | Hub + patch + SF/VF ports |
| MACs for interfaces on the ping path | FAQ in `lab-network-topology-dh5.md` |

---

## Manual one-liners (if you prefer not to use the script)

**Host**

```bash
unset KUBECONFIG
kubectl version
kubectl get nodes -o wide
kubectl get nodes -o json | jq '.items[].status.allocatable'
kubectl get ns
kubectl get pods -A -o wide
kubectl get deploy,ds,sts,svc -A
kubectl get network-attachment-definitions.k8s.cni.cncf.io -A
kubectl get dpuoperatorconfig,dpucluster,dpu,dpuflavor,dpuservice,dpuserviceinterface,dpuservicechain -A
kubectl get applications.argoproj.io -A
kubectl -n kube-system get helmchart
```

**DPU tenant**

```bash
KC=/tmp/dpu-cluster.kubeconfig
# if missing:
# kubectl -n dpf-operator-system get secret dpu-cluster-1-admin-kubeconfig \
#   -o jsonpath='{.data.admin\.conf}' | base64 -d > "$KC"

kubectl --kubeconfig=$KC version
kubectl --kubeconfig=$KC get nodes -o wide
kubectl --kubeconfig=$KC get ns
kubectl --kubeconfig=$KC get pods -A -o wide
kubectl --kubeconfig=$KC get deploy,ds,sts,svc -A
kubectl --kubeconfig=$KC get network-attachment-definitions.k8s.cni.cncf.io -A -o yaml
kubectl --kubeconfig=$KC get nodes -o jsonpath='{.items[0].status.allocatable}{"\n"}'
```

**DPU OVS (SSH to BlueField)**

```bash
sudo ovs-vsctl list-br
sudo ovs-vsctl list-ports br-sfc
sudo ovs-vsctl list-ports br-hbn
sudo ovs-vsctl show
ip -br link | grep -E 'pf0vf|sf|br-'
```

---

## How to use the dump in documentation

1. Run the script once when the lab is in a **PASS** state.
2. In narrative docs, **summarize** (tables of important pods / CRs), do not paste every Event.
3. Keep the raw `lab-state-*` folder under `working-directory/` (or attach to a GOAL paste) as evidence.
4. Never commit Secret contents — the script only lists secret **names**.

## “Errors” that are normal in the dump

| Message | Worry? |
|---|---|
| Tenant: `doesn't have a resource type "dpuoperatorconfig"` / `dpuservice` / `applications` / `helmchart` | **No** — those APIs exist only on **host** k3s. Script now skips them on tenant. |
| `version difference … client (1.36) … server (1.34)` | **No** — known lab skew (stripped DPU kubelet vs host kubectl). |
| `No resources found` on events / not-Running pods | **No** — empty is fine. |
| Host pods `Completed` (`helm-install-multus`, traefik install jobs) | **No** — finished Jobs, not failures. |

Related: [lab-network-topology-dh5.md](lab-network-topology-dh5.md).
