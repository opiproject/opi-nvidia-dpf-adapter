#!/usr/bin/env bash
# Lab full reset: Levels A→E in one shot (dh5 clean e2e restart).
# Leaves: k3s, cert-manager, Argo, NFD, Multus, br-dpu, DPF/OPI CRDs (Helm keep).
# Removes: OPI workload, adapter, DPF Helm+controllers+DPFOperatorConfig, Kamaji,
#          OPI dpu-operator ns/controller, DpuOperatorConfig, VendorProvider.
#
#   make lab-teardown-full
#   # or: ./hack/lab-teardown-full.sh
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
HELM="${HELM:-helm}"
ADAPTER_DIR="${ADAPTER_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
DPU_OPERATOR_NS="${DPU_OPERATOR_NS:-openshift-dpu-operator}"
DPF_NS="${DPF_NS:-dpf-operator-system}"

need_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1" >&2; exit 1; }; }
log() { printf '+ %s\n' "$*"; }

need_cmd "$KUBECTL"
need_cmd "$HELM"

log "===== Level A — OPI workload ====="
"$KUBECTL" delete servicefunctionchain --all -A --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" delete dataprocessingunit --all --ignore-not-found --wait=false 2>/dev/null || true
for kind in dpu bfb; do
  while read -r name; do
    [[ -z "${name}" ]] && continue
    "$KUBECTL" -n "${DPF_NS}" patch "${kind}" "${name}" --type=json \
      -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
  done < <("$KUBECTL" -n "${DPF_NS}" get "${kind}" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
done

log "===== Level B — adapter ====="
if [[ -d "${ADAPTER_DIR}" ]]; then
  (cd "${ADAPTER_DIR}" && make undeploy ignore-not-found=true) || true
fi
"$KUBECTL" -n "${DPU_OPERATOR_NS}" delete deploy opi-nvidia-dpf-adapter-controller-manager \
  --ignore-not-found --wait=false 2>/dev/null || true

log "===== Level C — clear NVIDIA annotations (if config still present) ====="
"$KUBECTL" annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/vendor- \
  lifecycle.opi.nvidia.com/vendor-operator-version- \
  --overwrite 2>/dev/null || true

log "===== Level D — DPF + Kamaji ====="
"$KUBECTL" -n "${DPF_NS}" delete dpucluster --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" delete secret dpu-cluster-1-admin-kubeconfig --ignore-not-found --wait=false 2>/dev/null || true
"$HELM" -n "${DPF_NS}" uninstall dpf-operator --ignore-not-found 2>/dev/null || true
# Stale DPFOperatorConfig blocks next LCM create-if-absent
"$KUBECTL" -n "${DPF_NS}" delete dpfoperatorconfig --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" patch dpfoperatorconfig dpfoperatorconfig --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" delete dpuflavor --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" delete deploy,sts,ds --all --ignore-not-found --wait=false 2>/dev/null || true
"$HELM" -n kamaji-system uninstall kamaji --ignore-not-found 2>/dev/null || true
"$KUBECTL" -n kamaji-system delete deploy,sts --all --ignore-not-found --wait=false 2>/dev/null || true

log "===== Level E — OPI dpu-operator ====="
"$KUBECTL" delete dpuoperatorconfig --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" patch dpuoperatorconfig dpu-operator-config --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
"$KUBECTL" delete vendorprovider --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" patch vendorprovider nvidia --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
"$KUBECTL" -n "${DPU_OPERATOR_NS}" delete deploy,ds,sts,svc,cm,secret,sa,role,rolebinding \
  --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" delete validatingwebhookconfiguration dpu-operator-validating-webhook-configuration \
  --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" delete ns "${DPU_OPERATOR_NS}" --ignore-not-found --wait=false 2>/dev/null || true

# Finalize stuck ns (merge-patch is a no-op for kubernetes finalizer)
if "$KUBECTL" get ns "${DPU_OPERATOR_NS}" >/dev/null 2>&1; then
  log "finalize ${DPU_OPERATOR_NS} if Terminating"
  "$KUBECTL" get ns "${DPU_OPERATOR_NS}" -o json \
    | python3 -c 'import sys,json; o=json.load(sys.stdin); o.setdefault("spec",{})["finalizers"]=[]; json.dump(o,sys.stdout)' \
    | "$KUBECTL" replace --raw "/api/v1/namespaces/${DPU_OPERATOR_NS}/finalize" -f - 2>/dev/null || true
fi

log "===== sanity ====="
"$KUBECTL" get ns "${DPU_OPERATOR_NS}" 2>/dev/null || echo "ns ${DPU_OPERATOR_NS} gone"
"$KUBECTL" get dpuoperatorconfig,vendorprovider 2>/dev/null || echo "no OPI config CRs"
"$HELM" -n "${DPF_NS}" list 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" get deploy,pods 2>/dev/null | head -20 || true
"$KUBECTL" get deploy,ds -A 2>/dev/null | grep -iE 'dpu-operator|dpf-|opi-nvidia|kamaji' || echo "no target workloads"
echo "OK lab-teardown-full"
