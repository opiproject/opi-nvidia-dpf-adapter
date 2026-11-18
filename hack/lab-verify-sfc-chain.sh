#!/usr/bin/env bash
# Phase C lab checks (C7): SFC emits chart service and interfaces, no
# empty-image pod, delete restores the default chain.
#
# Requires a card that is already DPF Ready. Does not reflash or delete a DPU.
#
# Optional:
#   SFC_NAD=dpf-operator-system/mybrsfc-lab
#   CHART_REPO=... CHART_NAME=parity-fw CHART_VERSION=0.1.0
#
# Usage:
#   KUBECTL=kubectl bash hack/lab-verify-sfc-chain.sh
#   make lab-verify-sfc-chain
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/lab-verify-common.sh
. "${SCRIPT_DIR}/lib/lab-verify-common.sh"

echo "== lab-verify-sfc-chain (no BFB change, no DPU delete) =="

require_ready_dpu || exit 1

dpf_dpu=$(lab_dpf_dpu_name)

echo "== service function chain =="
cat <<EOF | $KUBECTL apply -f - >/dev/null
apiVersion: config.openshift.io/v1
kind: ServiceFunctionChain
metadata:
  name: parity-sfc
  namespace: default
  annotations:
    dpu.nvidia.com/sfc-nad: ${SFC_NAD}
spec:
  networkFunctions:
  - name: parity-fw
    chart:
      repository: ${CHART_REPO}
      name: ${CHART_NAME}
      version: ${CHART_VERSION}
EOF
sleep 5
if $KUBECTL get dpuservice parity-fw -n default >/dev/null 2>&1; then
  ok "SFC emitted DPUService parity-fw"
else
  bad "SFC emitted DPUService parity-fw"
fi
if $KUBECTL get dpuserviceinterface parity-fw-in -n default >/dev/null 2>&1 && $KUBECTL get dpuserviceinterface parity-fw-out -n default >/dev/null 2>&1; then
  ok "SFC emitted in and out interfaces"
else
  bad "SFC emitted in and out interfaces"
fi
pods=$($KUBECTL get pods -A --no-headers 2>/dev/null | grep -c parity-fw || true)
if [ "${pods:-0}" = "0" ]; then
  ok "chart network function did not create an empty-image pod"
else
  bad "chart network function created a pod"
fi

$KUBECTL delete servicefunctionchain parity-sfc -n default --wait=true >/dev/null 2>&1 || true
sleep 5
if [ -n "$dpf_dpu" ] && $KUBECTL get dpuservicechain "opi-default-$dpf_dpu" -n "$NS" >/dev/null 2>&1; then
  ok "default chain returned after the SFC was deleted"
else
  bad "default chain returned after the SFC was deleted"
fi
if $KUBECTL get dpuservice parity-fw -n default >/dev/null 2>&1; then
  bad "SFC delete removed DPUService parity-fw"
else
  ok "SFC delete removed DPUService parity-fw"
fi

echo "This script did not delete a DPF DPU and did not change a BFB."
lab_verify_summary || exit 1
