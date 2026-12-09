#!/usr/bin/env bash
# Lab proof for ServiceFunctionChain → DPUService graph (M3 Step 9 / SFC PASS).
#
# Prerequisites: DPU OPERATIONAL=True, Multus + Argo namespaces OK
#   (make platform-verify-prereqs), chart-capable OPI SFC CRD installed.
# Lab HBN notes (learned on dh5):
#   - chart is doca-hbn:3.4.0 (not DPF TAG v26.4.0)
#   - DPUServiceInterface.network = dpf-operator-system/mybrhbn (br-hbn)
#   - helmChart.values.resources must include nvidia.com/bf_sf (deviceID)
#   - tenant kubeconfig secret key: admin.conf
#   - OPI SFC CRD must admit status.conditions (else no DPFReady); script
#     server-side-applies test/e2e/crds/opi/...servicefunctionchains.yaml
#
# Usage:
#   ./scripts/e2e/verify-sfc-legacy.sh              # apply sample + wait for children / DPFReady
#   VERIFY_ONLY=1 ./scripts/e2e/verify-sfc-legacy.sh  # skip apply; check existing objects
#   make verify-sfc-legacy
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
SFC_NAME="${SFC_NAME:-hbn-lab-chain}"
SFC_NS="${SFC_NS:-default}"
CHART_NF="${CHART_NF:-hbn}"                 # DPUService / serviceID name
HELM_CHART="${HELM_CHART:-doca-hbn}"        # NGC chart name (not DPF TAG)
SAMPLE="${SAMPLE:-config/samples/servicefunctionchain-hardware.yaml}"
TIMEOUT_S="${TIMEOUT_S:-600}"
VERIFY_ONLY="${VERIFY_ONLY:-0}"
fail=0

ok() { printf 'OK  %s\n' "$*"; }
bad() { printf 'BAD %s\n' "$*"; fail=1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }
}
need_cmd "$KUBECTL"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

if ! "$KUBECTL" get crd servicefunctionchains.config.openshift.io >/dev/null 2>&1; then
  bad "OPI ServiceFunctionChain CRD missing"
  echo "verify-sfc-legacy FAILED" >&2
  exit 1
fi

# Chart fields are required; openAPI may not expose them if CRD is image-only.
if ! "$KUBECTL" get crd servicefunctionchains.config.openshift.io -o yaml \
  | grep -q 'chart:'; then
  bad "SFC CRD has no chart fields (need HelmChartSource from dpu-operator#8 / pin c107ef71)"
  echo "verify-sfc-legacy FAILED" >&2
  exit 1
fi
ok "SFC CRD admits chart fields"

# DPFReady needs status.conditions on the OPI SFC CRD. Some lab installs leave
# status as an empty object; adapter then logs unknown field and skips status.
SFC_CRD_FIXTURE="${SFC_CRD_FIXTURE:-test/e2e/crds/opi/config.openshift.io_servicefunctionchains.yaml}"
if ! "$KUBECTL" get crd servicefunctionchains.config.openshift.io -o yaml \
  | grep -A20 'status:' | grep -q 'conditions:'; then
  if [[ ! -f "$SFC_CRD_FIXTURE" ]]; then
    bad "SFC CRD lacks status.conditions and fixture missing: $SFC_CRD_FIXTURE"
    echo "verify-sfc-legacy FAILED" >&2
    exit 1
  fi
  "$KUBECTL" apply --server-side --force-conflicts -f "$SFC_CRD_FIXTURE"
  ok "applied SFC CRD fixture (status.conditions)"
else
  ok "SFC CRD admits status.conditions"
fi

if [[ "$VERIFY_ONLY" != "1" ]]; then
  if [[ ! -f "$SAMPLE" ]]; then
    echo "missing sample: $SAMPLE" >&2
    exit 1
  fi
  "$KUBECTL" apply -f "$SAMPLE"
  ok "applied $SAMPLE"
fi

wait_jsonpath() {
  local kind="$1" name="$2" ns="$3" jp="$4" want="$5"
  local deadline=$(( SECONDS + TIMEOUT_S ))
  while (( SECONDS < deadline )); do
    got="$("$KUBECTL" get "$kind" "$name" -n "$ns" -o "jsonpath=${jp}" 2>/dev/null || true)"
    if [[ "$got" == "$want" ]]; then
      ok "$kind/$name ${jp}=${want}"
      return 0
    fi
    sleep 5
  done
  bad "$kind/$name timed out waiting for ${jp}=${want} (got '${got:-<empty>}')"
  return 1
}

wait_jsonpath dpuservices.svc.dpu.nvidia.com "$CHART_NF" "$SFC_NS" \
  '{.spec.helmChart.source.chart}' "$HELM_CHART" || true

wait_jsonpath dpuserviceinterfaces.svc.dpu.nvidia.com "${CHART_NF}-ifc" "$SFC_NS" \
  '{.spec.template.spec.template.spec.service.serviceID}' "$CHART_NF" || true

wait_jsonpath dpuservicechains.svc.dpu.nvidia.com "$SFC_NAME" "$SFC_NS" \
  '{.metadata.name}' "$SFC_NAME" || true

# DPFReady becomes True once children report Ready (NGC pull + Argo sync).
deadline=$(( SECONDS + TIMEOUT_S ))
while (( SECONDS < deadline )); do
  status="$("$KUBECTL" get servicefunctionchain "$SFC_NAME" -n "$SFC_NS" \
    -o jsonpath='{range .status.conditions[?(@.type=="DPFReady")]}{.status}{end}' 2>/dev/null || true)"
  if [[ "$status" == "True" ]]; then
    ok "ServiceFunctionChain/${SFC_NAME} DPFReady=True"
    break
  fi
  sleep 10
done
if [[ "${status:-}" != "True" ]]; then
  bad "ServiceFunctionChain/${SFC_NAME} DPFReady not True (got '${status:-<unset>}') — check Argo/NGC/child Ready"
fi

if [[ "$fail" -ne 0 ]]; then
  echo "verify-sfc-legacy FAILED" >&2
  exit 1
fi
echo "verify-sfc-legacy PASS"
