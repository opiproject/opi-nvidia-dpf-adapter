#!/usr/bin/env bash
# Prepare a basic k3s node for milestone 1.
# Installs cert-manager, Argo CD, and Node Feature Discovery if they are
# missing. Creates br-dpu. Installs Multus with the k3s recipe.
# Does not install Kamaji, DPF, or the DPU. Milestone 1 does that.
#
# Run as root on dh5, after the node is Ready:
#   make lab-prepare-cluster
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
HELM="${HELM:-helm}"
ADAPTER_DIR="${ADAPTER_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"

log() { printf '+ %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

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

log "Multus"
cd "$ADAPTER_DIR"
bash ./hack/lab-fix-multus-k3s.sh
"$KUBECTL" get crd network-attachment-definitions.k8s.cni.cncf.io >/dev/null

echo
echo "OK lab-prepare-cluster"
"$KUBECTL" get nodes
"$KUBECTL" get pods -n cert-manager
"$KUBECTL" get pods -n argocd
"$KUBECTL" get pods -n node-feature-discovery
echo "Next: build images, then ALLOW_OS_INSTALL=1 make lab-milestone-01-cluster"
