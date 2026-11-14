#!/usr/bin/env bash
# Fix Multus as primary CNI on lab k3s (dh5 lessons).
#
# Order matters:
#   1) inotify
#   2) flannel visible to thick Multus (/etc/cni/net.d)
#   3) Multus DS healthy + clusterNetwork=flannel (not podman)
#   4) copy multus-shim + sriov into k3s data/cni  *** BEFORE ***
#   5) install 00-multus.conflist into k3s agent CNI dir
#   6) verify node stays Ready; smoke-test a Multus secondary NAD optional
#
# Usage: bash ./hack/lab-fix-multus-k3s.sh
# Rollback: bash ./hack/lab-fix-multus-k3s.sh rollback
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
K3S_CNI_CONF="${K3S_CNI_CONF:-/var/lib/rancher/k3s/agent/etc/cni/net.d}"
K3S_CNI_BIN="${K3S_CNI_BIN:-/var/lib/rancher/k3s/data/cni}"
HOST_CNI_CONF="${HOST_CNI_CONF:-/etc/cni/net.d}"
FLANNEL_SRC="${FLANNEL_SRC:-$K3S_CNI_CONF/10-flannel.conflist}"
OPT_CNI_BIN="${OPT_CNI_BIN:-/opt/cni/bin}"

ok() { printf 'OK  %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

need_root() {
  [[ "$(id -u)" -eq 0 ]] || die "run as root on the k3s node"
}

rollback() {
  need_root
  echo "=== Rollback: flannel-only primary CNI ==="
  if [[ -f "${K3S_CNI_CONF}/00-multus.conflist" ]]; then
    mv -f "${K3S_CNI_CONF}/00-multus.conflist" \
      "${K3S_CNI_CONF}/00-multus.conflist.bak.$(date +%s)"
  fi
  systemctl restart k3s
  sleep 15
  "$KUBECTL" get node
  ok "rollback done — confirm node Ready"
}

fix_inotify() {
  sysctl -w fs.inotify.max_user_instances=8192 >/dev/null
  sysctl -w fs.inotify.max_user_watches=524288 >/dev/null
  if [[ ! -f /etc/sysctl.d/99-inotify.conf ]]; then
    printf 'fs.inotify.max_user_instances=8192\nfs.inotify.max_user_watches=524288\n' \
      > /etc/sysctl.d/99-inotify.conf
  fi
  ok "inotify limits"
}

ensure_flannel_for_daemon() {
  [[ -f "${FLANNEL_SRC}" ]] || die "missing ${FLANNEL_SRC}"
  cp -a "${FLANNEL_SRC}" "${HOST_CNI_CONF}/10-flannel.conflist"
  # Thick Multus DS watches /etc/cni/net.d — keep shim config on flannel
  cat > "${HOST_CNI_CONF}/00-multus.conf" <<'EOF'
{
  "cniVersion": "0.3.1",
  "name": "multus-cni-network",
  "type": "multus-shim",
  "logLevel": "verbose",
  "logToStderr": true,
  "capabilities": { "portMappings": true, "bandwidth": true },
  "clusterNetwork": "/host/etc/cni/net.d/10-flannel.conflist"
}
EOF
  ok "flannel + Multus daemon config under ${HOST_CNI_CONF}"
}

restart_multus() {
  "$KUBECTL" -n kube-system delete pod -l name=multus --ignore-not-found --wait=false
  sleep 8
  local pod
  pod="$("$KUBECTL" -n kube-system get pods -l name=multus -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  [[ -n "${pod}" ]] || die "no Multus pod"
  "$KUBECTL" -n kube-system wait --for=condition=Ready "pod/${pod}" --timeout=120s
  if ! "$KUBECTL" -n kube-system logs "${pod}" --tail=20 | grep -q 'API readiness check done'; then
    "$KUBECTL" -n kube-system logs "${pod}" --tail=40 || true
    die "Multus not ready — see logs"
  fi
  [[ -S /run/multus/multus.sock ]] || die "missing /run/multus/multus.sock"
  ok "Multus Running + socket"
}

copy_bins_first() {
  [[ -x "${OPT_CNI_BIN}/multus-shim" ]] || die "missing ${OPT_CNI_BIN}/multus-shim (is Multus DS installed?)"
  [[ -x "${OPT_CNI_BIN}/sriov" ]] || die "missing ${OPT_CNI_BIN}/sriov (run PHASE=1 lab-vf-sf-ping first)"
  cp -f "${OPT_CNI_BIN}/multus-shim" "${K3S_CNI_BIN}/multus-shim"
  cp -f "${OPT_CNI_BIN}/sriov" "${K3S_CNI_BIN}/sriov"
  chmod +x "${K3S_CNI_BIN}/multus-shim" "${K3S_CNI_BIN}/sriov"
  ok "copied multus-shim + sriov → ${K3S_CNI_BIN}"
}

install_k3s_multus_conflist() {
  cat > "${K3S_CNI_CONF}/00-multus.conflist" <<'EOF'
{
  "cniVersion": "0.3.1",
  "name": "multus-cni-network",
  "type": "multus-shim",
  "unix_socket_path": "/run/multus/multus.sock",
  "logLevel": "verbose",
  "logToStderr": true
}
EOF
  ok "wrote ${K3S_CNI_CONF}/00-multus.conflist"
}

verify_node_ready() {
  # Soft bounce kubelet networking without full k3s restart when possible;
  # full restart is more reliable after CNI conf change.
  systemctl restart k3s
  echo "waiting for API + Ready..."
  local i=0
  while (( i < 36 )); do
    if "$KUBECTL" get node -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True; then
      ok "node Ready"
      "$KUBECTL" get node
      return 0
    fi
    sleep 5
    i=$((i + 1))
  done
  echo "node not Ready — auto rollback" >&2
  rollback
  die "Multus enable failed; rolled back to flannel-only"
}

main() {
  need_root
  unset KUBECONFIG || true
  if [[ "${1:-}" == "rollback" ]]; then
    rollback
    exit 0
  fi

  echo "=== lab-fix-multus-k3s ==="
  "$KUBECTL" get node
  fix_inotify
  ensure_flannel_for_daemon
  restart_multus
  copy_bins_first
  install_k3s_multus_conflist
  verify_node_ready

  cat <<'EOF'

Next (clean ping-host):
  1) Ensure VF is on the host: ip -br link | grep enp13s0f0v10
     (if stuck in an old pod netns, recover before continuing)
  2) kubectl delete pod ping-host -n default --ignore-not-found
  3) kubectl apply -f config/samples/lab-vf-sf-ping/03-ping-host.yaml
  4) kubectl exec ping-host -n default -- ip -br link
     Want: net1 present (Multus + sriov), enp13s0f0v10 gone from host

Rollback anytime:
  bash ./hack/lab-fix-multus-k3s.sh rollback

EOF
}

main "$@"
