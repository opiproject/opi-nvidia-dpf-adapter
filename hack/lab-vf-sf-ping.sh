#!/usr/bin/env bash
# LEGACY phased script. The one-shot replacement is:
#   make lab-milestone-02-ping
# See docs/user-guide-lab-milestones.md
#
# Lab: host VF (vf10) + DPU SF ping-pair bring-up (path A).
#
# Phases:
#   1) host SR-IOV device plugin + sriov CNI + NAD
#   2) ping-host (host k3s) — needs working Multus; see README if broken
#   3) ping-dpu (DPU tenant)
#   4) DPUServiceInterface for pf0vf10
# Then: assign IPs + ping (printed at end). Glue/L2 may need a chain or
# temporary br-sfc fail_mode=standalone — see messages below.
#
# Multus-on-k3s (dh5 lessons): do NOT drop 00-multus into
# /var/lib/rancher/k3s/agent/etc/cni/net.d/ unless multus-shim (+ sriov)
# already exist in /var/lib/rancher/k3s/data/cni/. Wrong wiring → node
# NotReady. Full checklist: config/samples/lab-vf-sf-ping/README.md
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIR="${ROOT}/config/samples/lab-vf-sf-ping"
PHASE="${PHASE:-all}"   # all|1|2|3|4
TENANT_KUBECONFIG="${TENANT_KUBECONFIG:-/tmp/dpu-cluster.kubeconfig}"

ok() { printf 'OK  %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

need_host() {
  [[ -z "${KUBECONFIG:-}" ]] || [[ "${KUBECONFIG}" != *"dpu-cluster"* ]] || true
  unset KUBECONFIG 2>/dev/null || true
}

ensure_tenant_kubeconfig() {
  if [[ ! -s "${TENANT_KUBECONFIG}" ]]; then
    need_host
    "$KUBECTL" -n dpf-operator-system get secret dpu-cluster-1-admin-kubeconfig \
      -o jsonpath='{.data.admin\.conf}' | base64 -d > "${TENANT_KUBECONFIG}"
  fi
  [[ -s "${TENANT_KUBECONFIG}" ]] || die "empty ${TENANT_KUBECONFIG}"
}

phase1() {
  need_host
  echo "=== Phase 1: SR-IOV device plugin + CNI + NAD ==="
  "$KUBECTL" apply -f "${DIR}/00-sriov-device-plugin.yaml"
  "$KUBECTL" apply -f "${DIR}/01-sriov-cni.yaml"
  "$KUBECTL" -n sriov-device-plugin rollout status ds/kube-sriov-device-plugin --timeout=180s
  "$KUBECTL" -n sriov-device-plugin rollout status ds/kube-sriov-cni --timeout=120s

  echo "Waiting for nvidia.com/mlnx_sriov allocatable..."
  local i=0
  while (( i < 36 )); do
    got="$("$KUBECTL" get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/mlnx_sriov}' 2>/dev/null || true)"
    if [[ -n "${got}" && "${got}" != "0" ]]; then
      ok "node allocatable nvidia.com/mlnx_sriov=${got}"
      break
    fi
    sleep 5
    i=$((i + 1))
  done
  [[ -n "${got:-}" && "${got}" != "0" ]] || die "nvidia.com/mlnx_sriov not allocatable — check ds logs in sriov-device-plugin"

  "$KUBECTL" apply -f "${DIR}/02-host-nad.yaml"
  ok "NAD default/host-vf10"
  ls /opt/cni/bin/sriov >/dev/null 2>&1 && ok "host has /opt/cni/bin/sriov" || echo "WARN: /opt/cni/bin/sriov missing on this node — CNI DS may still be installing"
}

phase2() {
  need_host
  echo "=== Phase 2: ping-host ==="
  "$KUBECTL" apply -f "${DIR}/03-ping-host.yaml"
  "$KUBECTL" wait --for=condition=Ready pod/ping-host -n default --timeout=180s
  ok "ping-host Ready"
  "$KUBECTL" exec -n default ping-host -- ip -br link
}

phase3() {
  ensure_tenant_kubeconfig
  echo "=== Phase 3: ping-dpu (tenant) ==="
  # Stock mybrsfc uses nv-ipam with no pool → sandbox fail. Lab NAD = mybrhbn
  # shape (ovs/dpdk, no IPAM) on br-sfc; assign 10.10.10.x manually.
  "$KUBECTL" --kubeconfig="${TENANT_KUBECONFIG}" apply -f "${DIR}/04a-dpu-nad-mybrsfc-lab.yaml"
  "$KUBECTL" --kubeconfig="${TENANT_KUBECONFIG}" apply -f "${DIR}/04-ping-dpu.yaml"
  "$KUBECTL" --kubeconfig="${TENANT_KUBECONFIG}" wait --for=condition=Ready pod/ping-dpu -n default --timeout=180s
  ok "ping-dpu Ready"
  "$KUBECTL" --kubeconfig="${TENANT_KUBECONFIG}" exec -n default ping-dpu -- ip -br link
}

phase4() {
  need_host
  echo "=== Phase 4: DPUServiceInterface pf0vf10 ==="
  "$KUBECTL" apply -f "${DIR}/05-vf-interface.yaml"
  sleep 3
  "$KUBECTL" get dpuserviceinterface pf0vf10-rep -n default
  ok "pf0vf10-rep applied (check Ready=True)"
}

print_ping() {
  cat <<'EOF'

=== Assign IPs + ping (manual) ===

# DPU
kubectl --kubeconfig=/tmp/dpu-cluster.kubeconfig exec -it ping-dpu -n default -- bash -lc '
  ip addr add 10.10.10.1/24 dev net1 2>/dev/null || true
  ip link set net1 up
  ip -br addr show net1
'

# Host
kubectl exec -it ping-host -n default -- bash -lc '
  ip addr add 10.10.10.2/24 dev net1 2>/dev/null || true
  ip link set net1 up
  ip -br addr show net1
  ping -c3 10.10.10.1
'

If ping fails (Destination Host Unreachable): L2 not stitched.
br-sfc is fail_mode=secure with an empty OF table → drop.
Lab-only (dh5 PASS):
  sudo ovs-vsctl set Bridge br-sfc fail_mode=standalone
  sudo ovs-ofctl add-flow br-sfc 'priority=0,actions=NORMAL'   # required; standalone alone may leave empty flows
  # FDB: sudo ovs-appctl fdb/show br-sfc  (want host VF MAC + ping-dpu MAC)
Revert / durable path:
  DPUServiceChain (vf: pf0vf10 ↔ SF), then fail_mode=secure (do not leave NORMAL forever).

EOF
}

cd "$ROOT"
case "${PHASE}" in
  1) phase1; print_ping ;;
  2) phase2; print_ping ;;
  3) phase3; print_ping ;;
  4) phase4; print_ping ;;
  all)
    phase1
    phase2
    phase3
    phase4
    print_ping
    ;;
  *) die "PHASE must be all|1|2|3|4" ;;
esac
