#!/usr/bin/env bash
# Lab-only: deploy OPI dpu-operator on k3s with cert-manager, handling known flakes.
#
# Wraps upstream `task deploy-1c` and fixes what Level E / undeploy leave behind:
#   1) Wait until Terminating OPI CRDs are fully gone (or strip CRD finalizers)
#   2) deploy-1c with DEPLOY_PROFILE=upstream-certmanager on the CLI
#   3) Tolerate pod --all NotFound race if Deployment is Available
#   4) Re-apply config/crd so vendorproviders (etc.) cannot vanish mid-delete
#   5) Ensure webhook-server-cert + manager Ready
#
# Usage:
#   export REGISTRY=docker.io/<user>
#   export DPU_OPERATOR_DIR=~/dpu-operator
#   make lab-deploy-dpu-operator
#
# Idempotent: safe to re-run when manager is already up.
set -euo pipefail

REGISTRY="${REGISTRY:?set REGISTRY (e.g. docker.io/sknrao)}"
DPU_OPERATOR_DIR="${DPU_OPERATOR_DIR:-$HOME/dpu-operator}"
HOST_KUBECONFIG="${HOST_KUBECONFIG:-${KUBECONFIG:-$HOME/.kube/config}}"
KUBECTL="${KUBECTL:-kubectl}"
NS="${DPU_OPERATOR_NS:-openshift-dpu-operator}"

PATH="${PATH:-/usr/bin}"
[[ -d /usr/local/go/bin ]] && PATH="/usr/local/go/bin:${PATH}"
command -v go >/dev/null 2>&1 && PATH="$(go env GOPATH)/bin:${PATH}"
export PATH
export KUBECONFIG="$HOST_KUBECONFIG"
export REGISTRY

need_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1" >&2; exit 1; }; }
log() { printf '+ %s\n' "$*"; }

need_cmd "$KUBECTL"
need_cmd task
[[ -d "${DPU_OPERATOR_DIR}" ]] || { echo "missing DPU_OPERATOR_DIR=${DPU_OPERATOR_DIR}" >&2; exit 1; }
[[ -f "${HOST_KUBECONFIG}" ]] || { echo "missing kubeconfig ${HOST_KUBECONFIG}" >&2; exit 1; }

cd "${DPU_OPERATOR_DIR}"
log "cwd=$(pwd) branch=$(git branch --show-current 2>/dev/null || echo '?')"
log "REGISTRY=${REGISTRY} KUBECONFIG=${HOST_KUBECONFIG}"

OPI_CRD_GREP='config\.openshift\.io|dpuoperator|vendorprovider|servicefunction|dataprocessingunit'

wait_opi_crds_gone() {
  local i
  log "wait for Terminating OPI CRDs to finish (post Level E / undeploy race)"
  for i in $(seq 1 60); do
    local lines
    lines="$("$KUBECTL" get crd 2>/dev/null | grep -E "${OPI_CRD_GREP}" || true)"
    if [[ -z "${lines}" ]]; then
      log "no OPI CRDs present — clean slate"
      return 0
    fi
    # If CRDs exist and are not Terminating, leave them (re-deploy / idempotent).
    if ! echo "${lines}" | grep -qi Terminating; then
      log "OPI CRDs already present (not Terminating) — continue"
      return 0
    fi
    log "still Terminating (try ${i}/60):"
    echo "${lines}" | grep -i Terminating || true
    # After ~30s, strip CRD finalizers so Level E cannot block forever.
    if [[ "${i}" -ge 6 ]]; then
      local name
      while read -r name; do
        [[ -z "${name}" ]] && continue
        log "strip finalizers on CRD/${name}"
        "$KUBECTL" patch crd "${name}" --type=json \
          -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
      done < <("$KUBECTL" get crd -o jsonpath='{range .items[?(@.metadata.deletionTimestamp)]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E "${OPI_CRD_GREP}" || true)
    fi
    sleep 5
  done
  echo "ERROR: OPI CRDs still Terminating after wait" >&2
  "$KUBECTL" get crd | grep -E "${OPI_CRD_GREP}" || true
  exit 1
}

ensure_crds() {
  log "re-apply config/crd (fixes vendorproviders lost mid-delete)"
  if [[ ! -x bin/kustomize ]]; then
    task kustomize
  fi
  bin/kustomize build config/crd | "$KUBECTL" apply -f -
}

ensure_webhook_cert() {
  log "ensure webhook-server-cert in ${NS}"
  if "$KUBECTL" -n "${NS}" get secret webhook-server-cert >/dev/null 2>&1; then
    log "secret/webhook-server-cert present"
    return 0
  fi
  "$KUBECTL" apply -f - <<EOF
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: dpu-operator-selfsigned-issuer
  namespace: ${NS}
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: dpu-operator-serving-cert
  namespace: ${NS}
spec:
  dnsNames:
  - dpu-operator-webhook-service.${NS}.svc
  - dpu-operator-webhook-service.${NS}.svc.cluster.local
  issuerRef:
    kind: Issuer
    name: dpu-operator-selfsigned-issuer
  secretName: webhook-server-cert
EOF
  "$KUBECTL" -n "${NS}" wait --for=condition=Ready \
    certificate/dpu-operator-serving-cert --timeout=180s
  "$KUBECTL" annotate validatingwebhookconfiguration \
    dpu-operator-validating-webhook-configuration \
    cert-manager.io/inject-ca-from="${NS}/dpu-operator-serving-cert" \
    --overwrite 2>/dev/null || true
  "$KUBECTL" -n "${NS}" delete pod -l control-plane=controller-manager --ignore-not-found
}

deploy_ok() {
  "$KUBECTL" -n "${NS}" get deploy dpu-operator-controller-manager >/dev/null 2>&1 || return 1
  local avail
  avail="$("$KUBECTL" -n "${NS}" get deploy dpu-operator-controller-manager \
    -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
  [[ "${avail}" == "True" ]] || return 1
  "$KUBECTL" -n "${NS}" get secret webhook-server-cert >/dev/null 2>&1 || return 1
  "$KUBECTL" get crd dpuoperatorconfigs.config.openshift.io >/dev/null 2>&1 || return 1
  "$KUBECTL" get crd vendorproviders.config.openshift.io >/dev/null 2>&1 || return 1
  "$KUBECTL" get crd servicefunctionchains.config.openshift.io >/dev/null 2>&1 || return 1
  return 0
}

wait_opi_crds_gone

log "task deploy-1c (DEPLOY_PROFILE=upstream-certmanager)"
set +e
task deploy-1c \
  KUBECONFIG_HOST="${HOST_KUBECONFIG}" \
  DEPLOY_PROFILE=upstream-certmanager
deploy_rc=$?
set -e
if [[ "${deploy_rc}" -ne 0 ]]; then
  log "task deploy-1c exited ${deploy_rc} (often pod --all wait flake) — final gate decides pass/fail"
fi

ensure_crds
ensure_webhook_cert

log "wait manager Available"
"$KUBECTL" -n "${NS}" rollout status deploy/dpu-operator-controller-manager --timeout=300s
"$KUBECTL" -n "${NS}" wait --for=condition=Available \
  deploy/dpu-operator-controller-manager --timeout=300s

if ! deploy_ok; then
  echo "ERROR: deploy gate failed (this is the real failure — ignore task noise above)" >&2
  "$KUBECTL" -n "${NS}" get deploy,pods,secret,certificate || true
  "$KUBECTL" get crd | grep -E "${OPI_CRD_GREP}" || true
  exit 1
fi

log "===== gate ====="
"$KUBECTL" -n "${NS}" get deploy,pods,secret
"$KUBECTL" get crd dpuoperatorconfigs.config.openshift.io \
  vendorproviders.config.openshift.io \
  servicefunctionchains.config.openshift.io
if [[ "${deploy_rc}" -ne 0 ]]; then
  echo "OK dpu-operator deploy (task deploy-1c non-zero tolerated; gate passed)"
else
  echo "OK dpu-operator deploy"
fi
