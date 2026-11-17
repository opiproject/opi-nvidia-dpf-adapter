#!/usr/bin/env bash
# Install whereabouts for default-sriov-net IPAM (step 7 / lab-verify-parity).
#
# Pin: binary + manifests from k8snetworkplumbingwg/whereabouts v0.9.4.
# Copies the plugin into both CNI dirs dpu-daemon / Multus search on k3s:
#   /opt/cni/bin
#   /var/lib/rancher/k3s/data/cni
#
#   make lab-install-whereabouts
#   # or from lab-prepare-cluster / lab-verify-parity
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
WHEREABOUTS_VERSION="${WHEREABOUTS_VERSION:-v0.9.4}"
OPT_CNI_BIN="${OPT_CNI_BIN:-/opt/cni/bin}"
K3S_CNI_BIN="${K3S_CNI_BIN:-/var/lib/rancher/k3s/data/cni}"
RAW="https://raw.githubusercontent.com/k8snetworkplumbingwg/whereabouts/${WHEREABOUTS_VERSION}/doc/crds"
BIN_URL="https://github.com/k8snetworkplumbingwg/whereabouts/releases/download/${WHEREABOUTS_VERSION}/whereabouts-amd64"

log() { printf '+ %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || die "run as root on the k3s node (writes ${OPT_CNI_BIN})"
command -v "$KUBECTL" >/dev/null || die "missing kubectl"
command -v curl >/dev/null || die "missing curl"

log "whereabouts binary ${WHEREABOUTS_VERSION} → ${OPT_CNI_BIN} and ${K3S_CNI_BIN}"
mkdir -p "$OPT_CNI_BIN" "$K3S_CNI_BIN"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
curl -fsSL -o "$tmp" "$BIN_URL" || die "download failed: $BIN_URL (asset is whereabouts-amd64)"
chmod +x "$tmp"
cp -f "$tmp" "${OPT_CNI_BIN}/whereabouts"
cp -f "$tmp" "${K3S_CNI_BIN}/whereabouts"
[[ -x "${OPT_CNI_BIN}/whereabouts" && -x "${K3S_CNI_BIN}/whereabouts" ]] \
  || die "whereabouts not executable in CNI dirs"
ls -la "${OPT_CNI_BIN}/whereabouts" "${K3S_CNI_BIN}/whereabouts"

log "whereabouts CRDs + DaemonSet (${WHEREABOUTS_VERSION})"
"$KUBECTL" apply -f "${RAW}/daemonset-install.yaml"
"$KUBECTL" apply -f "${RAW}/whereabouts.cni.cncf.io_ippools.yaml"
"$KUBECTL" apply -f "${RAW}/whereabouts.cni.cncf.io_overlappingrangeipreservations.yaml"

# DS name/namespace from upstream install manifest
if "$KUBECTL" -n kube-system get ds whereabouts >/dev/null 2>&1; then
  "$KUBECTL" -n kube-system rollout status ds/whereabouts --timeout=180s
else
  log "whereabouts DaemonSet not named kube-system/whereabouts — listing:"
  "$KUBECTL" get ds -A | grep -i whereabouts || true
fi

echo "OK lab-install-whereabouts ${WHEREABOUTS_VERSION}"
