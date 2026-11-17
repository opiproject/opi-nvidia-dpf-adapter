# dh5 lab — cluster inventory (clean summary)

**Collected:** 2026-11-14T16:50:22Z (snapshot — predates the current
daemon + `ping-sf` lab path).  
**Raw dump:** `working-directory/lab-state-20261114T165022Z/`  
**Topology:** [lab-network-topology-dh5.md](lab-network-topology-dh5.md)  
**Current lab commands:** [user-guide-lab-milestones.md](../user-guide-lab-milestones.md)
(tenant ping workload is now `DPUService` `ping-sf`, not Multus `ping-dpu`).

Two Kubernetes clusters:

| Cluster | Role | API / node |
|---|---|---|
| **Host k3s** | Control plane (OPI, DPF, Argo, Multus, `ping-host`) | `dh5` · `172.22.1.5` · `v1.36.4+k3s1` |
| **DPU tenant** (Kamaji) | Workloads on the BlueField (HBN; snapshot had `ping-dpu`) | `dh5-bluefield-3` · `172.22.222.8` · API `v1.34.0` |

---

## 1. Host k3s

### Node

| Field | Value |
|---|---|
| Name | `dh5` |
| Status | Ready (control-plane) |
| Version | `v1.36.4+k3s1` |
| Internal IP | `172.22.1.5` |
| OS | Ubuntu 22.04.5 LTS |
| Allocatable | CPU 64 · ~128 GiB RAM · **`nvidia.com/mlnx_sriov=1`** |

### Namespaces (Active)

`argocd` · `cert-manager` · `default` · `dpf-operator-system` · `kamaji-system` · `kube-system` · `node-feature-discovery` · `openshift-dpu-operator` · `opi-nvidia-dpf-adapter-system` · `sriov-device-plugin`

### Important pods (Running)

| Namespace | Pod / role |
|---|---|
| `opi-nvidia-dpf-adapter-system` | adapter controller-manager · nvidia VSP |
| `openshift-dpu-operator` | OPI `dpu-operator` controller · network-resources-injector |
| `dpf-operator-system` | DPF operator / provisioning / dpuservice controllers · `dh5-dms` · Kamaji CM · `dpu-cluster-1` · keepalived · in-cluster helpers |
| `kamaji-system` | Kamaji + etcd |
| `argocd` | Argo CD (Synced apps to DPU services) |
| `cert-manager` | cert-manager stack |
| `kube-system` | **Multus** (`multus-vzm65`) · CoreDNS · Traefik |
| `sriov-device-plugin` | SR-IOV device plugin + sriov CNI |
| `node-feature-discovery` | NFD |
| `default` | **`ping-host`** (VF Multus lab pod) |

Completed (OK): `helm-install-multus`, traefik install Jobs.

### Notable services

| Service | Type | Notes |
|---|---|---|
| `dpf-operator-system/dpu-cluster-1` | NodePort `32649` | Kamaji API front |
| `dpf-operator-system/bfb-registry` | NodePort `32111` | BFB registry |
| `kube-system/traefik` | LoadBalancer → `172.22.1.5` | Ingress |
| Argo / cert-manager / webhooks | ClusterIP | Control plane |

### OPI / DPF custom resources

| Kind | Name | Status |
|---|---|---|
| `DpuOperatorConfig` | `dpu-operator-config` | ComponentsReady |
| `VendorProvider` | `nvidia` | Available=True |
| `DPFOperatorConfig` | `dpfoperatorconfig` | Ready / Success |
| `DPUCluster` | `dpu-cluster-1` | Ready · type=kamaji · k8s `v1.34.0` · 1 node |
| `DPU` | `dh5-bluefield-3` | Ready · Operational=True |
| `DPUFlavor` | `dpf-lab-ovs-flavor` | Present |

### DPUServices / interfaces / chain

| Kind | Name | Ready |
|---|---|---|
| `DPUService` | `hbn` (+ platform services: multus, flannel, ovs-cni, sriov-device-plugin, sfc-controller, …) | True |
| `DPUServiceInterface` | `hbn-ifc` (service/net0) | True |
| `DPUServiceInterface` | **`pf0vf10-rep`** (vf) | True |
| `DPUServiceChain` | `hbn-lab-chain` | True |

### Argo Applications

All listed apps **Synced / Healthy** (including `dpu-cluster-1-hbn`, multus, flannel, ovs-cni, sriov-device-plugin, sfc-controller, …).

### Multus on host

| Item | Value |
|---|---|
| HelmChart | `kube-system/multus` → chart `rke2-multus` (FAILED=False) |
| Pod | `kube-system/multus-vzm65` Running |

### Host network (for topology)

| Interface | MAC | Notes |
|---|---|---|
| `eno12399np0` | `d4:04:e6:d8:0c:70` | On `br-dpu` |
| `br-dpu` | `d4:04:e6:d8:0c:70` | Mgmt bridge |
| `enp13s0f0np0` | `9c:63:c0:e4:b7:d0` | BlueField PF0 |
| `enp13s0f0v0` | `36:4d:ee:90:f5:c2` | Mgmt VF · member of `br-dpu` |
| `enp13s0f0v10` | *(in pod while ping-host runs)* | Lab VF → `ping-host` net1 |

`br-dpu` IPs: `172.22.1.5/16`, VIP `172.22.1.200/32`. Members: `eno12399np0`, `enp13s0f0v0`.

### Host NADs

| Namespace | Name | Role |
|---|---|---|
| `default` | `host-vf10` | Lab Multus → VF for `ping-host` |
| `default` | `default-sriov-net` | OPI dpu-cni (not used for VF↔SF ping) |
| `openshift-dpu-operator` | `dpunfcni-conf` | OPI DPU CNI conf |

---

## 2. DPU tenant (Kamaji)

### Node

| Field | Value |
|---|---|
| Name | `dh5-bluefield-3` |
| Status | Ready |
| Version | kubelet/API **`v1.34.x`** (client kubectl on host is 1.36 — skew warning only) |
| Internal IP | `172.22.222.8` |
| OS | Ubuntu 24.04.4 LTS (BlueField) |
| Allocatable | CPU 16 · ~25 GiB RAM · **`nvidia.com/bf_sf=19`** |

### Namespaces

`default` · `dpf-operator-system` · `kube-system` (+ system lease/public)

### Important pods (all Running)

| Namespace | Pod / role |
|---|---|
| `default` | **`ping-dpu`** · **`dpu-cluster-1-hbn-ds-…`** (HBN) |
| `dpf-operator-system` | Multus · Flannel · OVS CNI · SR-IOV device plugin · SFC controller · NVIDIA IPAM node · CNI installer · NPD |
| `kube-system` | CoreDNS · kube-proxy |

### Services

| Service | Notes |
|---|---|
| `default/dpu-cluster-1-hbn` | HBN ClusterIP `:8765` |
| `kube-system/kube-dns` | DNS |
| `dpf-operator-system/…-node-problem-detector` | NPD |

### NetworkAttachmentDefinitions (tenant)

| Namespace | Name | Role |
|---|---|---|
| `default` | **`mybrsfc-lab`** | Lab ping (no nv-ipam) → `ping-dpu` |
| `dpf-operator-system` | `mybrsfc` | Stock SFC NAD (nv-ipam; not used for ping) |
| `dpf-operator-system` | `mybrhbn` | HBN bridge NAD |
| `dpf-operator-system` | `iprequest` | IPAM helper |

Full YAML: `working-directory/lab-state-20261114T165022Z/dpu-tenant/08-nads.yaml`.

### Not on the tenant (expected)

OPI / DPF control CRs, Argo, and k3s `HelmChart` objects exist **only on the host**. Empty/error lines for those in older dumps are normal.

---

## 3. Lab ping workloads (cross-cluster)

| Side | Pod | Cluster | Dataplane |
|---|---|---|---|
| Host | `default/ping-host` | Host k3s | Multus → VF `enp13s0f0v10` · IP `10.10.10.2` |
| DPU | `default/ping-dpu` | Tenant | Multus → SF on `br-sfc` · IP `10.10.10.1` |
| Glue | `pf0vf10-rep` + lab OVS on `br-sfc` | Host CR + DPU OVS | Representor ↔ SF |

Full path: [lab-network-topology-dh5.md](lab-network-topology-dh5.md).

---

## 4. How to refresh

```bash
cd ~/opi-nvidia-dpf-adapter
unset KUBECONFIG
make lab-collect-cluster-state
# then update this doc from the new working-directory/lab-state-* folder
```

Guide to what to keep: [lab-cluster-state.md](lab-cluster-state.md).
