# Install guide (end users)

**Audience:** operators who install NVIDIA BlueField-3 support through the
OPI **dpu-operator**. You do **not** need to clone this adapter repository or
run `make deploy`.

**Developers** building or testing the companion: use
[developer-workflow.md](developer-workflow.md) instead.

## What you get

1. Install `dpu-operator` with a released adapter image
   (`NvidiaDpfAdapterImage`).
2. Apply `DpuOperatorConfig` with `spec.vendor: nvidia`.
3. The operator ensures (or adopts) the companion; the companion registers
   `VendorProvider/nvidia` and can Helm-install pinned DPF.
4. Host detection creates a `DataProcessingUnit`; you attach pods and (optionally)
   apply a `ServiceFunctionChain`.

Contract details: [hybrid-integration-design.md](hybrid-integration-design.md).  
Support window: DPF **[v26.4.0, v27.0.0)**, BlueField-3 only
([api-versions.md](api-versions.md), [configuration.md](configuration.md)).

## Prerequisites

| Requirement | Notes |
|-------------|--------|
| Kubernetes | Compatible with the operator release you install (adapter pin tracks **v1.36** class clusters in `config/versions.yaml`) |
| Node Feature Discovery | BlueField PCI → feature labels; adapter hardware path expects the profile / `dpu` feature labels |
| Multus | Secondary networks for attach / SFC |
| cert-manager | Required before DPF Helm install |
| Argo CD | Required by DPF; `application.namespaces` must include `argocd` and `dpf-operator-system` (comma-separated, no brackets) |
| Registry pull | Cluster can pull `NvidiaDpfAdapterImage` and DPF chart/images |
| BlueField-3 | Host PCI `15b3` / `a2dc`\|`a2dd` (not `c2d3`); product name **BlueField-3** |
| OOB / bridge | Site-specific (VIP, `br-dpu`, BFB URL) — see [configuration.md](configuration.md) **Lab-specific** if you are not on the reference host |

Platform bring-up scripts in this repo (`make platform-prepare`) are for
**developers** validating on k3s; production clusters should meet the same
component list through your usual installers.

## 1. Install dpu-operator and set the adapter image

Install a dpu-operator build that includes the VendorProvider SPI (companion
ensure). Point the manager env at a **released** adapter tag (prefer digest):

```yaml
# on the dpu-operator Deployment / config
- name: NvidiaDpfAdapterImage
  value: docker.io/opiproject/opi-nvidia-dpf-adapter@sha256:0df160377076d87e0f51497e9f2e67051fc85fa539f8e7c426e4fa9d896cab0d
```

Default in operator samples is often
`quay.io/opiproject/opi-nvidia-dpf-adapter:latest` — override for production.

How to publish that tag from the adapter tree: [release.md](release.md)
(maintainers only).

## 2. Apply DpuOperatorConfig

```yaml
apiVersion: config.openshift.io/v1
kind: DpuOperatorConfig
metadata:
  name: dpu-operator-config
  annotations:
    # Optional fallback for older CRDs without spec.vendor
    lifecycle.opi.nvidia.com/vendor: nvidia
    lifecycle.opi.nvidia.com/vendor-operator-version: v26.4.0
spec:
  logLevel: 2
  vendor: nvidia
```

Sample in this repo: `config/samples/dpuoperatorconfig-nvidia.yaml`.

```sh
kubectl apply -f dpuoperatorconfig-nvidia.yaml
```

Expect:

- Companion Deployment Running (operator namespace **or** already-running
  out-of-tree companion — prefer **one**, not both).
- `VendorProvider/nvidia` with `Available=True`.
- `DpuOperatorConfig` conditions include `VendorProviderAvailable=True` and
  progress toward Ready / DPF lifecycle Ready as documented by the operator.

Do **not** also `make deploy` this adapter on the same cluster unless you are
deliberately using the out-of-tree-only path and have disabled in-namespace
ensure (developer scenario).

## 3. Wait for detection (host DataProcessingUnit)

With NFD + daemon + companion VSP healthy, `dpu-daemon` creates the host
`DataProcessingUnit` (`nvidia-bluefield-<serial>-host`). Do **not** hand-apply
a second host CR for the same card.

```sh
kubectl get dataprocessingunit -A
kubectl get vendorprovider nvidia -o yaml
```

DPF children (device / flavor / BFB / DPU) appear as the mapping and LCM
progress. Flavor / BFB pins are product defaults unless your operator/adapter
overlay overrides them.

## 4. Attach a workload pod

Use the OPI CNI path:

- Device resource: `openshift.io/dpu`
- NAD: typically `default-sriov-net` (no spoofchk/trust/link_state/min_tx_rate/max_tx_rate on BlueField-3 — [configuration.md](configuration.md))

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: example-dpu-pod
  annotations:
    k8s.v1.cni.cncf.io/networks: default-sriov-net
spec:
  containers:
  - name: app
    image: registry.k8s.io/e2e-test-images/agnhost:2.45
    command: ["sleep", "3600"]
    resources:
      requests:
        openshift.io/dpu: "1"
      limits:
        openshift.io/dpu: "1"
```

Confirm the pod is Ready and `net1` (or your NAD interface) has an address.

## 5. Apply a ServiceFunctionChain (optional)

Apply an OPI `ServiceFunctionChain` in the namespace your platform expects
(NVIDIA parity places chains that share host VFs / `p0` in
`dpf-operator-system`). The companion FieldMapping emits DPF
`DPUService` / `DPUServiceInterface` / `DPUServiceChain` children.

```sh
kubectl apply -f your-servicefunctionchain.yaml
kubectl get servicefunctionchain -A
kubectl -n dpf-operator-system get dpuservice,dpuserviceinterface,dpuservicechain
```

Samples under `config/samples/` are **developer / hardware** references; trim
site names and chart repos before production use.

## 6. Teardown

Prefer the smallest cleanup that matches your goal:

| Goal | Action |
|------|--------|
| Remove workloads | Delete OPI `ServiceFunctionChain` / pods; let DPF children GC |
| Remove NVIDIA enablement | Delete or clear `DpuOperatorConfig` vendor / annotations per operator policy |
| Full lab-style reset | Developers: `make teardown` in this repo — **not** the end-user path |

Ownership and what the companion must not delete:
[hybrid-integration-design.md](hybrid-integration-design.md) and
[user-guide-teardown.md](user-guide-teardown.md) (ops detail; lab-oriented).

## Related docs

| Doc | Audience |
|-----|----------|
| This page | End users |
| [developer-workflow.md](developer-workflow.md) | Contributors |
| [release.md](release.md) | Maintainers publishing images |
| [configuration.md](configuration.md) | Product vs site-specific values |
| [adapter-overview.md](adapter-overview.md) | Architecture / roadmap |
