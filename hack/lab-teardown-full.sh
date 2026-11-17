#!/usr/bin/env bash
# Lab full reset: Levels A→E in one shot (dh5 clean e2e restart).
# Leaves: k3s, cert-manager, Argo (empty of DPF apps), NFD, Multus, br-dpu,
#         DPF/OPI CRDs (Helm keep policy).
# Removes: OPI workload, adapter, DPF Helm+Argo apps+controllers+DPFOperatorConfig,
#          Kamaji, OPI dpu-operator, DpuOperatorConfig, VendorProvider.
#
# Gate FAILS if dpf-operator-system / openshift-dpu-operator / adapter still have
# Deployments or non-Terminated pods.
#
#   make lab-teardown-full
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
HELM="${HELM:-helm}"
ADAPTER_DIR="${ADAPTER_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
DPU_OPERATOR_NS="${DPU_OPERATOR_NS:-openshift-dpu-operator}"
DPF_NS="${DPF_NS:-dpf-operator-system}"
ADAPTER_NS="${ADAPTER_NS:-opi-nvidia-dpf-adapter-system}"

need_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1" >&2; exit 1; }; }
log() { printf '+ %s\n' "$*"; }

need_cmd "$KUBECTL"
need_cmd "$HELM"

log "===== Level A — OPI workload ====="
# Remove the flash trigger first. While a node has dpu=true, dpu-daemon
# recreates the host DataProcessingUnit that is deleted below.
"$KUBECTL" delete nodefeaturerule opi-nvidia-bluefield-dpu --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" label node --all dpu- 2>/dev/null || true
"$KUBECTL" delete servicefunctionchain --all -A --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" delete dataprocessingunit --all --ignore-not-found --wait=false 2>/dev/null || true
for kind in dpu bfb dpudevice; do
  while read -r name; do
    [[ -z "${name}" ]] && continue
    "$KUBECTL" -n "${DPF_NS}" patch "${kind}" "${name}" --type=json \
      -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
    "$KUBECTL" -n "${DPF_NS}" delete "${kind}" "${name}" --ignore-not-found --wait=false 2>/dev/null || true
  done < <("$KUBECTL" -n "${DPF_NS}" get "${kind}" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
done

log "===== Level B — adapter ====="
if [[ -d "${ADAPTER_DIR}" ]]; then
  (cd "${ADAPTER_DIR}" && make undeploy ignore-not-found=true) || true
fi
"$KUBECTL" delete ns "${ADAPTER_NS}" --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" -n "${DPU_OPERATOR_NS}" delete deploy opi-nvidia-dpf-adapter-controller-manager \
  --ignore-not-found --wait=false 2>/dev/null || true

log "===== Level C — clear NVIDIA annotations (if config still present) ====="
"$KUBECTL" annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/vendor- \
  lifecycle.opi.nvidia.com/vendor-operator-version- \
  --overwrite 2>/dev/null || true

log "===== Level D — stop Argo from recreating DPF, then Helm/workloads ====="
# Without this, Argo re-applies in-cluster-* Deployments after helm uninstall.
if "$KUBECTL" get crd applications.argoproj.io >/dev/null 2>&1; then
  log "delete Argo Applications (all namespaces)"
  "$KUBECTL" delete applications.argoproj.io --all -A --ignore-not-found --wait=false 2>/dev/null || true
fi
if "$KUBECTL" get crd applicationsets.argoproj.io >/dev/null 2>&1; then
  "$KUBECTL" delete applicationsets.argoproj.io --all -A --ignore-not-found --wait=false 2>/dev/null || true
fi

"$KUBECTL" -n "${DPF_NS}" delete dpucluster --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" delete secret dpu-cluster-1-admin-kubeconfig --ignore-not-found --wait=false 2>/dev/null || true
"$HELM" -n "${DPF_NS}" uninstall dpf-operator --ignore-not-found 2>/dev/null || true

"$KUBECTL" -n "${DPF_NS}" delete dpfoperatorconfig --all --ignore-not-found --wait=false 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" patch dpfoperatorconfig dpfoperatorconfig --type=json \
  -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" delete dpuflavor --all --ignore-not-found --wait=false 2>/dev/null || true

# Sweep workloads twice (Argo/finalizers can race the first delete).
for _ in 1 2 3; do
  "$KUBECTL" -n "${DPF_NS}" delete deploy,sts,ds,job,cronjob --all --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n "${DPF_NS}" delete pods --all --force --grace-period=0 --ignore-not-found 2>/dev/null || true
  sleep 2
done

"$HELM" -n kamaji-system uninstall kamaji --ignore-not-found 2>/dev/null || true
"$KUBECTL" -n kamaji-system delete deploy,sts,pods --all --ignore-not-found --wait=false --force --grace-period=0 2>/dev/null || true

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

if "$KUBECTL" get ns "${DPU_OPERATOR_NS}" >/dev/null 2>&1; then
  log "finalize ${DPU_OPERATOR_NS} if Terminating"
  "$KUBECTL" get ns "${DPU_OPERATOR_NS}" -o json \
    | python3 -c 'import sys,json; o=json.load(sys.stdin); o.setdefault("spec",{})["finalizers"]=[]; json.dump(o,sys.stdout)' \
    | "$KUBECTL" replace --raw "/api/v1/namespaces/${DPU_OPERATOR_NS}/finalize" -f - 2>/dev/null || true
fi

log "===== wait for empty namespaces ====="
for i in $(seq 1 30); do
  dpf_deploys="$("$KUBECTL" -n "${DPF_NS}" get deploy,sts,ds -o name 2>/dev/null | wc -l | tr -d ' ')"
  dpf_pods="$("$KUBECTL" -n "${DPF_NS}" get pods -o name 2>/dev/null | wc -l | tr -d ' ')"
  if [[ "${dpf_deploys}" == "0" && "${dpf_pods}" == "0" ]]; then
    break
  fi
  log "dpf-operator-system still has workloads (deploy/sts/ds=${dpf_deploys} pods=${dpf_pods}) — re-sweep ${i}/30"
  if "$KUBECTL" get crd applications.argoproj.io >/dev/null 2>&1; then
    "$KUBECTL" delete applications.argoproj.io --all -A --ignore-not-found --wait=false 2>/dev/null || true
  fi
  "$KUBECTL" -n "${DPF_NS}" delete deploy,sts,ds,job --all --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n "${DPF_NS}" delete pods --all --force --grace-period=0 --ignore-not-found 2>/dev/null || true
  sleep 3
done

log "===== gate (must be empty) ====="
fail=0
if "$KUBECTL" get ns "${DPU_OPERATOR_NS}" >/dev/null 2>&1; then
  echo "BAD ns ${DPU_OPERATOR_NS} still present" >&2
  fail=1
fi
if "$KUBECTL" get dpuoperatorconfig 2>/dev/null | grep -q .; then
  echo "BAD DpuOperatorConfig still present" >&2
  "$KUBECTL" get dpuoperatorconfig >&2 || true
  fail=1
fi
if "$KUBECTL" get vendorprovider 2>/dev/null | grep -q .; then
  echo "BAD VendorProvider still present" >&2
  "$KUBECTL" get vendorprovider >&2 || true
  fail=1
fi
if [[ -n "$("$HELM" -n "${DPF_NS}" list -q 2>/dev/null || true)" ]]; then
  echo "BAD Helm releases still in ${DPF_NS}:" >&2
  "$HELM" -n "${DPF_NS}" list >&2 || true
  fail=1
fi
if [[ -n "$("$HELM" -n kamaji-system list -q 2>/dev/null || true)" ]]; then
  echo "BAD Helm releases still in kamaji-system:" >&2
  "$HELM" -n kamaji-system list >&2 || true
  fail=1
fi

leftover="$("$KUBECTL" -n "${DPF_NS}" get deploy,sts,ds,pods -o name 2>/dev/null || true)"
if [[ -n "${leftover}" ]]; then
  echo "BAD workloads still in ${DPF_NS}:" >&2
  echo "${leftover}" >&2
  fail=1
fi
targets="$("$KUBECTL" get deploy,ds -A 2>/dev/null | grep -iE 'dpu-operator|dpf-|opi-nvidia|kamaji' || true)"
if [[ -n "${targets}" ]]; then
  echo "BAD target workloads still cluster-wide:" >&2
  echo "${targets}" >&2
  fail=1
fi

"$KUBECTL" get ns "${DPU_OPERATOR_NS}" 2>/dev/null || echo "ns ${DPU_OPERATOR_NS} gone"
"$KUBECTL" get dpuoperatorconfig,vendorprovider 2>/dev/null || echo "no OPI config CRs"
"$HELM" -n "${DPF_NS}" list 2>/dev/null || true
"$KUBECTL" -n "${DPF_NS}" get deploy,pods 2>/dev/null || echo "${DPF_NS} empty"

if [[ "${fail}" -ne 0 ]]; then
  echo "lab-teardown-full FAILED gate" >&2
  exit 1
fi
echo "OK lab-teardown-full"
