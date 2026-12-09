#!/usr/bin/env bash
# Install whereabouts for default-sriov-net IPAM (step 7 / verify-parity).
#
# Manifests: config/samples/whereabouts/ (vendored from a passing dh5 run,
# image pinned to v0.9.4). Binary: GitHub release asset whereabouts-amd64, or
# WHEREABOUTS_BIN=/path/to/whereabouts if you already have the live-state copy.
#
# Copies the plugin into both CNI dirs Multus/dpu-daemon search on k3s:
#   /opt/cni/bin
#   /var/lib/rancher/k3s/data/cni
#
#   make platform-install-whereabouts
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
WHEREABOUTS_VERSION="${WHEREABOUTS_VERSION:-v0.9.4}"
OPT_CNI_BIN="${OPT_CNI_BIN:-/opt/cni/bin}"
K3S_CNI_BIN="${K3S_CNI_BIN:-/var/lib/rancher/k3s/data/cni}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MANIFEST_DIR="${WHEREABOUTS_MANIFEST_DIR:-${ROOT}/config/samples/whereabouts}"
BIN_URL="https://github.com/k8snetworkplumbingwg/whereabouts/releases/download/${WHEREABOUTS_VERSION}/whereabouts-amd64"

log() { printf '+ %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || die "run as root on the k3s node (writes ${OPT_CNI_BIN})"
command -v "$KUBECTL" >/dev/null || die "missing kubectl"
[[ -d "$MANIFEST_DIR" ]] || die "missing manifests dir: $MANIFEST_DIR"

log "whereabouts binary ${WHEREABOUTS_VERSION} → ${OPT_CNI_BIN} and ${K3S_CNI_BIN}"
mkdir -p "$OPT_CNI_BIN" "$K3S_CNI_BIN"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
if [[ -n "${WHEREABOUTS_BIN:-}" ]]; then
  [[ -x "$WHEREABOUTS_BIN" || -f "$WHEREABOUTS_BIN" ]] || die "WHEREABOUTS_BIN not found: $WHEREABOUTS_BIN"
  cp -f "$WHEREABOUTS_BIN" "$tmp"
  chmod +x "$tmp"
  log "using WHEREABOUTS_BIN=$WHEREABOUTS_BIN"
else
  command -v curl >/dev/null || die "missing curl (or set WHEREABOUTS_BIN=...)"
  curl -fsSL -o "$tmp" "$BIN_URL" || die "download failed: $BIN_URL (asset is whereabouts-amd64)"
  chmod +x "$tmp"
fi
cp -f "$tmp" "${OPT_CNI_BIN}/whereabouts"
cp -f "$tmp" "${K3S_CNI_BIN}/whereabouts"
[[ -x "${OPT_CNI_BIN}/whereabouts" && -x "${K3S_CNI_BIN}/whereabouts" ]] \
  || die "whereabouts not executable in CNI dirs"
ls -la "${OPT_CNI_BIN}/whereabouts" "${K3S_CNI_BIN}/whereabouts"

log "apply vendored CRDs + install.yaml from ${MANIFEST_DIR}"
"$KUBECTL" apply -f "${MANIFEST_DIR}/crd-ippools.yaml"
"$KUBECTL" apply -f "${MANIFEST_DIR}/crd-overlappingrangeipreservations.yaml"
"$KUBECTL" apply -f "${MANIFEST_DIR}/install.yaml"

"$KUBECTL" -n kube-system rollout status ds/whereabouts --timeout=180s

echo "OK platform-install-whereabouts ${WHEREABOUTS_VERSION}"
