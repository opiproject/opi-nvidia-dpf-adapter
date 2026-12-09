#!/usr/bin/env bash
# Read-only check of host prereqs that block Create → OPERATIONAL.
# Mirrors pkg/lifecycle CheckDependencies (Multus + Argo namespaces) plus
# the lab BF-3 flavor annotation expectation.
#
# Usage: ./scripts/platform/verify-operational-prereqs.sh
#    or: make platform-verify-prereqs
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
ARGO_NS="${ARGO_NS:-argocd}"
DPF_NS="${DPF_NS:-dpf-operator-system}"
WANT_NAMESPACES="${ARGO_NS},${DPF_NS}"
LAB_FLAVOR="${LAB_FLAVOR:-dpf-lab-ovs-flavor}"
fail=0

ok() { printf 'OK  %s\n' "$*"; }
bad() { printf 'BAD %s\n' "$*"; fail=1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }
}
need_cmd "$KUBECTL"

# Multus registers the hyphenated CRD name (not networkattachmentdefinitions…).
if "$KUBECTL" get crd network-attachment-definitions.k8s.cni.cncf.io >/dev/null 2>&1; then
  ok "Multus NAD CRD present"
else
  bad "Multus NAD CRD missing (NetworkFunctionNADError / OPERATIONAL stuck)"
fi

if "$KUBECTL" get crd applications.argoproj.io >/dev/null 2>&1; then
  ok "Argo CD Application CRD present"
else
  bad "Argo CD Application CRD missing"
fi

cur="$("$KUBECTL" -n "$ARGO_NS" get cm argocd-cmd-params-cm \
  -o jsonpath='{.data.application\.namespaces}' 2>/dev/null || true)"
if [[ "$cur" == "$WANT_NAMESPACES" ]]; then
  ok "application.namespaces=${cur}"
else
  bad "application.namespaces='${cur:-<unset>}' want '${WANT_NAMESPACES}' (make platform-fix-argo-namespaces)"
fi

if "$KUBECTL" get dpuflavor "$LAB_FLAVOR" -n "$DPF_NS" >/dev/null 2>&1; then
  ovs="$("$KUBECTL" get dpuflavor "$LAB_FLAVOR" -n "$DPF_NS" -o yaml 2>/dev/null | grep -c 'OVS_DOCA="yes"' || true)"
  hp="$("$KUBECTL" get dpuflavor "$LAB_FLAVOR" -n "$DPF_NS" -o yaml 2>/dev/null | grep -c 'hugepages=3072' || true)"
  if [[ "${ovs}" -ge 1 && "${hp}" -ge 1 ]]; then
    ok "DPUFlavor ${LAB_FLAVOR} has OVS_DOCA=yes + hugepages"
  else
    bad "DPUFlavor ${LAB_FLAVOR} missing OVS_DOCA/hugepages (immutable — recreate flavor + DPU)"
  fi
else
  bad "DPUFlavor ${LAB_FLAVOR} absent — apply config/samples/dpuflavor-bf3-hardware.yaml before Create"
fi

if [[ "$fail" -ne 0 ]]; then
  echo "operational prereqs FAILED" >&2
  exit 1
fi
echo "operational prereqs OK"
