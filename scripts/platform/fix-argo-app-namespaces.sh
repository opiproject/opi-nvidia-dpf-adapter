#!/usr/bin/env bash
# Fix Argo CD apps-in-any-namespace for DPF Applications in dpf-operator-system.
# Helm often stamps application.namespaces as "[argocd dpf-operator-system]"
# (list form). Argo then never reconciles Apps → DPUServices stay Pending.
#
# Usage: ./scripts/platform/fix-argo-app-namespaces.sh
#    or: make platform-fix-argo-namespaces
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
ARGO_NS="${ARGO_NS:-argocd}"
DPF_NS="${DPF_NS:-dpf-operator-system}"
WANT="${ARGO_NS},${DPF_NS}"

if ! "$KUBECTL" get ns "$ARGO_NS" >/dev/null 2>&1; then
  echo "namespace $ARGO_NS missing — install Argo first" >&2
  exit 1
fi

cur="$("$KUBECTL" -n "$ARGO_NS" get cm argocd-cmd-params-cm \
  -o jsonpath='{.data.application\.namespaces}' 2>/dev/null || true)"
echo "current application.namespaces=${cur:-<unset>}"

"$KUBECTL" -n "$ARGO_NS" patch cm argocd-cmd-params-cm --type merge \
  -p "{\"data\":{\"application.namespaces\":\"${WANT}\"}}"

# Restart application controller so the param is picked up.
"$KUBECTL" -n "$ARGO_NS" delete pod -l app.kubernetes.io/name=argocd-application-controller \
  --wait=false 2>/dev/null || true
"$KUBECTL" -n "$ARGO_NS" rollout restart statefulset -l app.kubernetes.io/name=argocd-application-controller \
  2>/dev/null || true

echo "set application.namespaces=${WANT}"
echo "verify: kubectl -n ${ARGO_NS} get cm argocd-cmd-params-cm -o jsonpath='{.data.application\\.namespaces}{\"\\n\"}'"
echo "want exactly: ${WANT}  (no [brackets])"
