#!/usr/bin/env bash
# Lab bring-up from clean cluster through OVS-DOCA flavor.
# STOPS before DataProcessingUnit apply (flash/reboot).
#
# Prereqs already on host: k3s, cert-manager, Argo, NFD, Multus CRD optional
# (installed here), br-dpu, BF-3. dpu-operator tree at DPU_OPERATOR_DIR with
# lab/spi-sfc-e2e (or equivalent SPI+SFC) and Hub images for REGISTRY.
#
#   export REGISTRY=docker.io/sknrao
#   export DPU_OPERATOR_DIR=~/dpu-operator
#   export IMG=docker.io/sknrao/opi-nvidia-dpf-adapter:spi-sfc-e2e
#   make lab-bringup-pre-create
set -euo pipefail

REGISTRY="${REGISTRY:?set REGISTRY}"
DPU_OPERATOR_DIR="${DPU_OPERATOR_DIR:-$HOME/dpu-operator}"
IMG="${IMG:-${REGISTRY}/opi-nvidia-dpf-adapter:spi-sfc-e2e}"
ADAPTER_DIR="${ADAPTER_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
HOST_KUBECONFIG="${HOST_KUBECONFIG:-${KUBECONFIG:-$HOME/.kube/config}}"
DPF_NS="${DPF_NS:-dpf-operator-system}"
KUBECTL="${KUBECTL:-kubectl}"
VIP="${DPUCLUSTER_VIP:-172.22.1.200}"
BR="${DPUCLUSTER_BRIDGE:-br-dpu}"

export REGISTRY DPU_OPERATOR_DIR HOST_KUBECONFIG KUBECONFIG="$HOST_KUBECONFIG" IMG

need_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1" >&2; exit 1; }; }
log() { printf '+ %s\n' "$*"; }

need_cmd "$KUBECTL"
need_cmd make
need_cmd docker

cd "${ADAPTER_DIR}"
log "adapter=$(pwd) @ $(git rev-parse --short HEAD 2>/dev/null || echo '?')"
log "REGISTRY=${REGISTRY} DPU_OPERATOR_DIR=${DPU_OPERATOR_DIR} IMG=${IMG}"

log "===== 1) OPI dpu-operator deploy ====="
make lab-deploy-dpu-operator

log "===== 2) adapter image + deploy ====="
make check-docker-context
# Rebuild when FORCE_ADAPTER_REBUILD=1, or when Hub lacks the tag. A stale
# :spi-sfc-e2e on Hub (pre-detection) leaves VendorProvider without
# spec.detection and the daemon never creates a DataProcessingUnit.
if [[ "${FORCE_ADAPTER_REBUILD:-0}" == "1" ]] || ! docker manifest inspect "${IMG}" >/dev/null 2>&1; then
  log "build+push adapter ${IMG} (FORCE_ADAPTER_REBUILD=${FORCE_ADAPTER_REBUILD:-0})"
  docker login docker.io
  make docker-build docker-push IMG="${IMG}"
  docker manifest inspect "${IMG}" >/dev/null
fi
echo "OK Hub ${IMG}"
make deploy IMG="${IMG}"
"$KUBECTL" -n opi-nvidia-dpf-adapter-system rollout status \
  deploy/opi-nvidia-dpf-adapter-controller-manager --timeout=300s
"$KUBECTL" get nodefeaturerule opi-nvidia-bluefield-profile >/dev/null

log "===== 3) DpuOperatorConfig (LCM → DPF) ====="
# spec.vendor=nvidia makes dpu-operator require VendorProvider/nvidia. The
# adapter registers it (Available=True) when it starts, so wait for that first;
# otherwise the operator could also start its own in-namespace companion and
# two managers would reconcile. The annotations stay for adapters that read
# the lifecycle intent from them.
log "wait VendorProvider/nvidia Available (registered by the side-installed adapter)"
for i in $(seq 1 60); do
  vp="$("$KUBECTL" get vendorprovider nvidia \
    -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
  [[ "${vp}" == "True" ]] && break
  sleep 5
done
[[ "${vp:-}" == "True" ]] || { echo "BAD VendorProvider/nvidia is not Available" >&2; exit 1; }
"$KUBECTL" apply -f - <<EOF
apiVersion: config.openshift.io/v1
kind: DpuOperatorConfig
metadata:
  name: dpu-operator-config
  annotations:
    lifecycle.opi.nvidia.com/vendor: nvidia
    lifecycle.opi.nvidia.com/vendor-operator-version: v26.4.0
spec:
  logLevel: 2
  vendor: nvidia
EOF

log "wait VendorOperatorReady"
for i in $(seq 1 60); do
  ready="$("$KUBECTL" get dpuoperatorconfig dpu-operator-config \
    -o jsonpath='{.status.conditions[?(@.type=="VendorOperatorReady")].status}' 2>/dev/null || true)"
  if [[ "${ready}" == "True" ]]; then
    break
  fi
  sleep 5
done
"$KUBECTL" get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
ready="$("$KUBECTL" get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{.status.conditions[?(@.type=="VendorOperatorReady")].status}' 2>/dev/null || true)"
[[ "${ready}" == "True" ]] || { echo "BAD VendorOperatorReady!=True" >&2; exit 1; }
"$KUBECTL" get vendorprovider nvidia >/dev/null

log "===== 4) Argo namespaces + Multus ====="
# Multus belongs with cert-manager/Argo in M1 Step 0b when possible.
# Careful k3s recipe (rke2-multus) — never thick-as-primary (NotReady on dh5).
make lab-fix-argo-app-namespaces
bash ./hack/lab-fix-multus-k3s.sh
"$KUBECTL" get crd network-attachment-definitions.k8s.cni.cncf.io >/dev/null

log "===== 5) Kamaji + DPUCluster ====="
make lab-kamaji
"$KUBECTL" -n "${DPF_NS}" patch dpfoperatorconfig dpfoperatorconfig --type merge \
  -p '{"spec":{"kamajiClusterManager":{"disable":false},"staticClusterManager":{"disable":true}}}'
"$KUBECTL" apply -f config/samples/dpucluster-kamaji-lab.yaml

log "wait DPUCluster Ready + VIP ${VIP} on ${BR}"
for i in $(seq 1 60); do
  phase="$("$KUBECTL" -n "${DPF_NS}" get dpucluster dpu-cluster-1 \
    -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  if [[ "${phase}" == "Ready" ]] && ip -4 addr show "${BR}" 2>/dev/null | grep -q "${VIP}"; then
    break
  fi
  sleep 5
done
"$KUBECTL" -n "${DPF_NS}" get dpucluster dpu-cluster-1
ip -4 addr show "${BR}" | grep "${VIP}" || { echo "BAD VIP ${VIP} not on ${BR}" >&2; exit 1; }

log "===== 6) OVS-DOCA flavor (stop before Create/reboot) ====="
"$KUBECTL" apply -f config/samples/dpuflavor-bf3-lab.yaml
"$KUBECTL" -n "${DPF_NS}" get dpuflavor dpf-lab-ovs-flavor

echo
echo "OK lab-bringup-pre-create"
echo "STOP — Create/reboot not started."
echo "dpu-daemon is not scheduled yet: no node has dpu=true, so no host DataProcessingUnit exists."
echo "To start the flash: kubectl apply -f config/samples/nodefeaturerule-bluefield-dpu.yaml"
echo "(make lab-milestone-01-cluster does this when ALLOW_OS_INSTALL=1.)"
echo "Do NOT also apply config/samples/dataprocessingunit-bf3-lab.yaml; dpu-daemon creates the host CR."
echo "Then M3 Step 6 post-reboot ops before SFC."
