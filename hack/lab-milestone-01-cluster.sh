#!/usr/bin/env bash
# Milestone 1 — DPF operator, Kamaji, and a Ready cluster on the DPU.
#
# Pass: DPF DPU phase=Ready, DPUCluster Ready, tenant node Ready.
# A second run does not apply a BFB and does not delete a DPU.
#
# Already up:
#   make lab-milestone-01-cluster
#
# Card has no DPU yet (this installs an OS and reboots the host):
#   ALLOW_OS_INSTALL=1 REGISTRY=docker.io/sknrao \
#     DPU_OPERATOR_DIR=~/dpu-operator make lab-milestone-01-cluster
#
# Fresh flash stops for the DPU password. After you set it, continue with:
#   DPU_HOST=<dpu-oob-ip> DPU_PASS='<new-password>' make lab-milestone-01-cluster
#
# Guide: docs/user-guide-lab-milestones.md
set -euo pipefail

REGISTRY="${REGISTRY:-}"
DPU_OPERATOR_DIR="${DPU_OPERATOR_DIR:-$HOME/dpu-operator}"
IMG="${IMG:-}"
ADAPTER_DIR="${ADAPTER_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
DPF_NS="${DPF_NS:-dpf-operator-system}"
KUBECTL="${KUBECTL:-kubectl}"
VIP="${DPUCLUSTER_VIP:-172.22.1.200}"
BR="${DPUCLUSTER_BRIDGE:-br-dpu}"
TENANT_KUBECONFIG="${TENANT_KUBECONFIG:-/tmp/dpu-cluster.kubeconfig}"
CREATE_TIMEOUT_SEC="${CREATE_TIMEOUT_SEC:-3600}"
ALLOW_OS_INSTALL="${ALLOW_OS_INSTALL:-0}"

log() { printf '+ %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing command: $1"; }

dpu_phase() {
  "$KUBECTL" get dpu -n "$DPF_NS" -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' 2>/dev/null || true
}

dpu_is_ready() {
  dpu_phase | grep -q ' Ready$'
}

tenant_node_ready() {
  [[ -s "$TENANT_KUBECONFIG" ]] || return 1
  "$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" get nodes --no-headers 2>/dev/null | grep -q ' Ready'
}

fetch_tenant_kubeconfig() {
  "$KUBECTL" -n "$DPF_NS" get secret dpu-cluster-1-admin-kubeconfig \
    -o jsonpath='{.data.admin\.conf}' | base64 -d >"$TENANT_KUBECONFIG"
  [[ -s "$TENANT_KUBECONFIG" ]]
}

print_password_stop() {
  cat <<EOF

Milestone 1 is waiting on the DPU login, not on another install.
The BFB reboot drops the old OOB address. Find the new one from the host:

  ip -4 neigh show dev ${BR}
  screen /dev/rshim0/console

On the console, log in as ubuntu / ubuntu and set a new password.
Then rerun this same command with the new address and password:

  DPU_HOST=<dpu-oob-ip> DPU_USER=ubuntu DPU_PASS='<new-password>' \\
    make lab-milestone-01-cluster

EOF
}

cd "$ADAPTER_DIR"
need "$KUBECTL"

if dpu_is_ready; then
  log "DPF DPU already Ready — not applying a BFB"
else
  if ! dpu_phase | grep -q .; then
    if [[ "$ALLOW_OS_INSTALL" != "1" ]]; then
      cat <<EOF >&2
No DPF DPU exists. Creating one installs an OS and reboots the host.
Rerun when that is intended:

  ALLOW_OS_INSTALL=1 REGISTRY=docker.io/sknrao \\
    DPU_OPERATOR_DIR=~/dpu-operator make lab-milestone-01-cluster
EOF
      exit 2
    fi
    [[ -n "$REGISTRY" ]] || die "set REGISTRY (example: docker.io/sknrao)"
    export REGISTRY DPU_OPERATOR_DIR IMG
    log "bring-up through Kamaji and DPUCluster (stops inside that script before Create)"
    bash ./hack/lab-bringup-pre-create.sh
    log "applying DataProcessingUnit — this can flash the card and reboot"
    "$KUBECTL" apply -f config/samples/dpuflavor-bf3-lab.yaml
    "$KUBECTL" apply -f config/samples/dataprocessingunit-bf3-lab.yaml
  else
    log "DPU exists and is not Ready — waiting, not reapplying the BFB"
    log "$(dpu_phase)"
  fi

  log "waiting up to ${CREATE_TIMEOUT_SEC}s for DPU phase=Ready"
  deadline=$((SECONDS + CREATE_TIMEOUT_SEC))
  while (( SECONDS < deadline )); do
    if dpu_is_ready; then
      break
    fi
    log "$(dpu_phase | tr '\n' '; ')"
    sleep 30
  done
  dpu_is_ready || die "DPU did not reach Ready. Current: $(dpu_phase)"
fi

"$KUBECTL" -n "$DPF_NS" get dpucluster dpu-cluster-1
ip -4 addr show "$BR" | grep -q "$VIP" || die "VIP ${VIP} is not on ${BR}"
fetch_tenant_kubeconfig || die "could not read tenant kubeconfig secret"

if ! tenant_node_ready; then
  if [[ -n "${DPU_HOST:-}" && -n "${DPU_PASS:-}" ]]; then
    log "tenant node is not Ready — stripping kubelet config on ${DPU_HOST}"
    make lab-strip-bf-kubelet-config
    deadline=$((SECONDS + 600))
    while (( SECONDS < deadline )); do
      tenant_node_ready && break
      sleep 15
    done
  fi
fi

if ! tenant_node_ready; then
  print_password_stop
  exit 2
fi

echo
echo "OK milestone 1"
"$KUBECTL" get dpu -n "$DPF_NS"
"$KUBECTL" -n "$DPF_NS" get dpucluster dpu-cluster-1
"$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" get nodes -o wide
echo "Next: make lab-milestone-02-ping"
