#!/usr/bin/env bash
# Prepare a basic k3s node for milestone 1.
# Installs cert-manager, Argo CD, and Node Feature Discovery if they are
# missing. Creates br-dpu. Ensures Multus (skips if already healthy).
# Does not install Kamaji, DPF, or the DPU. Milestone 1 does that.
#
# Run as root on dh5, after the node is Ready:
#   make platform-prepare
#
# Multus: if the NAD CRD exists and a Multus pod is Running, this does not
# reinstall Multus or restart k3s. To force a Multus reinstall:
#   FORCE_MULTUS_REINSTALL=1 make platform-prepare
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
HELM="${HELM:-helm}"
ADAPTER_DIR="${ADAPTER_DIR:-$(cd "$(dirname "$0")/../.." && pwd)}"

log() { printf '+ %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

multus_healthy() {
  "$KUBECTL" get crd network-attachment-definitions.k8s.cni.cncf.io >/dev/null 2>&1 || return 1
  "$KUBECTL" -n kube-system get pods 2>/dev/null | grep -qiE 'multus.*Running' || return 1
  return 0
}

[[ "$(id -u)" -eq 0 ]] || die "run as root on the k3s node"
command -v "$KUBECTL" >/dev/null || die "missing kubectl"
command -v "$HELM" >/dev/null || die "missing helm"

ready="$("$KUBECTL" get nodes -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
[[ "$ready" == "True" ]] || die "k3s node is not Ready"

log "cert-manager"
"$HELM" repo add jetstack https://charts.jetstack.io
"$HELM" repo update
"$KUBECTL" create namespace cert-manager --dry-run=client -o yaml | "$KUBECTL" apply -f -
"$HELM" upgrade --install cert-manager jetstack/cert-manager \
  -n cert-manager --set crds.enabled=true --wait

log "Argo CD"
"$HELM" repo add argo https://argoproj.github.io/argo-helm
"$HELM" repo update
"$KUBECTL" create namespace argocd --dry-run=client -o yaml | "$KUBECTL" apply -f -
"$HELM" upgrade --install argo-cd argo/argo-cd -n argocd --wait \
  --set configs.params.'application\.namespaces'="argocd\,dpf-operator-system"

log "Node Feature Discovery"
"$HELM" repo add nfd https://kubernetes-sigs.github.io/node-feature-discovery/charts
"$HELM" repo update
"$HELM" upgrade --install node-feature-discovery nfd/node-feature-discovery \
  -n node-feature-discovery --create-namespace --wait

log "br-dpu"
ip link add name br-dpu type bridge 2>/dev/null || true
ip link set br-dpu up
ip link show br-dpu

# dpu-daemon copies /dpu-cni → /var/lib/cni/bin/dpu-cni inside the pod.
# That mount is host CniDir (/opt/cni on k3s PackageMode, or /var/lib/cni).
# CopyFile does not mkdir; missing bin/ → CrashLoopBackOff.
log "host CNI bin dirs for dpu-daemon"
mkdir -p /opt/cni/bin /var/lib/cni/bin
# k3s also loads plugins from its data dir — symlink after first copy if needed.
mkdir -p /var/lib/rancher/k3s/data/cni
ls -ld /opt/cni/bin /var/lib/cni/bin /var/lib/rancher/k3s/data/cni

# default-sriov-net (parity) uses whereabouts IPAM; binary must be on the host
# before dpu-daemon delegates IPAM. Safe to re-run (pinned version).
log "whereabouts (parity / default-sriov-net IPAM)"
bash "${ADAPTER_DIR}/scripts/platform/install-whereabouts.sh"

log "Multus"
cd "$ADAPTER_DIR"
export FORCE_MULTUS_REINSTALL="${FORCE_MULTUS_REINSTALL:-0}"
if [[ "${FORCE_MULTUS_REINSTALL}" != "1" ]] && multus_healthy; then
  log "Multus already healthy (NAD CRD + Running pod) — not reinstalling, not restarting k3s"
  "$KUBECTL" -n kube-system get pods | grep -i multus || true
else
  if [[ "${FORCE_MULTUS_REINSTALL}" == "1" ]]; then
    log "FORCE_MULTUS_REINSTALL=1 — running Multus recipe (still no auto-rollback)"
  else
    log "Multus missing or not Running — installing (no auto-rollback, no k3s restart by default)"
  fi
  bash ./scripts/platform/fix-multus-k3s.sh
fi
"$KUBECTL" get crd network-attachment-definitions.k8s.cni.cncf.io >/dev/null

echo
echo "OK platform-prepare"
"$KUBECTL" get nodes
"$KUBECTL" get pods -n cert-manager
"$KUBECTL" get pods -n argocd
"$KUBECTL" get pods -n node-feature-discovery
echo "Next: ALLOW_OS_INSTALL=1 REGISTRY=docker.io/sknrao DPU_OPERATOR_DIR=~/dpu-operator make hardware-bringup"
