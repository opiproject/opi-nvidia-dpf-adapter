# Lab chart: `parity-fw`

Minimal SFC network function for C5/C7. Consumes DPF-injected `net0` (in)
and `net1` (out), bridges them, and optionally assigns `labAddress` so
`lab-verify-sfc-chain` can ping the function.

## Push (Docker Hub OCI)

```bash
export REGISTRY=docker.io/sknrao
docker login -u sknrao
helm registry login registry-1.docker.io -u sknrao
make lab-push-parity-fw-chart
```

Lands as `oci://registry-1.docker.io/sknrao/parity-fw:0.1.0`.

## C7

`SFC_NAD` must exist on the **DPU tenant** (Multus there), not only on the host:

```bash
KC=/tmp/dpu-cluster.kubeconfig
kubectl --kubeconfig=$KC create ns dpf-operator-system --dry-run=client -o yaml \
  | kubectl --kubeconfig=$KC apply -f -
# lab-verify-sfc-chain now applies mybrsfc-lab on the tenant automatically
```

```bash
SFC_NAD=dpf-operator-system/mybrsfc-lab \
CHART_REPO=oci://registry-1.docker.io/sknrao \
CHART_NAME=parity-fw \
CHART_VERSION=0.1.0 \
TENANT_KUBECONFIG=/tmp/dpu-cluster.kubeconfig \
  make lab-verify-sfc-chain
```
