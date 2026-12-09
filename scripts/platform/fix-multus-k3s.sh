#!/usr/bin/env bash
# Careful Multus-on-k3s recipe (dh5).
#
# Uses official k3s pattern: HelmChart rke2-multus with confDir/binDir pointed
# at k3s paths (https://docs.k3s.io/networking/multus-ipams).
# Does NOT use thick multus-shim as a hand-rolled primary CNI (that caused
# NotReady races on dh5).
#
# Safety (after dh5 containerd wedge from aggressive reinstall+rollback):
#   - If Multus is already healthy, exit 0 without touching k3s (default).
#   - Never auto-rollback. Rollback is manual only.
#   - Does not restart k3s unless RESTART_K3S=1.
#
# Usage:
#   bash ./scripts/platform/fix-multus-k3s.sh              # install if needed
#   FORCE_MULTUS_REINSTALL=1 bash ./scripts/platform/fix-multus-k3s.sh
#   RESTART_K3S=1 bash ./scripts/platform/fix-multus-k3s.sh   # after first install if CNI not picked up
#   bash ./scripts/platform/fix-multus-k3s.sh rollback     # flannel-only again (manual)
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHART_YAML="${ROOT}/config/samples/vf-sf-ping/multus-k3s-helmchart.yaml"
K3S_CNI_CONF="${K3S_CNI_CONF:-/var/lib/rancher/k3s/agent/etc/cni/net.d}"
K3S_CNI_BIN="${K3S_CNI_BIN:-/var/lib/rancher/k3s/data/cni}"
OPT_CNI_BIN="${OPT_CNI_BIN:-/opt/cni/bin}"
READY_WATCH_S="${READY_WATCH_S:-60}"
RESTART_K3S="${RESTART_K3S:-0}"
FORCE_MULTUS_REINSTALL="${FORCE_MULTUS_REINSTALL:-0}"
SKIP_IF_HEALTHY="${SKIP_IF_HEALTHY:-1}"

ok() { printf 'OK  %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARN: $*" >&2; }

need_root() {
  [[ "$(id -u)" -eq 0 ]] || die "run as root on the k3s node"
}

node_ready() {
  "$KUBECTL" get node -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -qx True
}

multus_healthy() {
  "$KUBECTL" get crd network-attachment-definitions.k8s.cni.cncf.io >/dev/null 2>&1 || return 1
  "$KUBECTL" -n kube-system get pods 2>/dev/null | grep -qiE 'multus.*Running' || return 1
  return 0
}

wait_node_ready() {
  local label="$1" secs="${2:-120}" i=0
  echo "waiting for node Ready (${label}, ${secs}s)..."
  while (( i < secs / 5 )); do
    if node_ready; then
      ok "node Ready (${label})"
      return 0
    fi
    sleep 5
    i=$((i + 1))
  done
  return 1
}

rollback() {
  need_root
  echo "=== Rollback: remove rke2-multus HelmChart + Multus CNI bits ==="
  echo "NOTE: this restarts k3s once. Prefer only when Multus is known-broken."
  "$KUBECTL" -n kube-system delete helmchart multus --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete helmchartconfig multus --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete ds -l app=multus --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete ds kube-multus-ds --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete ds rke2-multus --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete pods -l app=rke2-multus --force --grace-period=0 --ignore-not-found 2>/dev/null || true

  shopt -s nullglob
  for f in "${K3S_CNI_CONF}"/00-multus* "${K3S_CNI_CONF}"/multus.d; do
    [[ -e "$f" ]] || continue
    mv -f "$f" "${f}.bak.$(date +%s)" 2>/dev/null || rm -rf "$f"
  done
  shopt -u nullglob

  rm -f /etc/cni/net.d/00-multus.conf 2>/dev/null || true

  systemctl restart k3s
  sleep 20
  wait_node_ready "rollback" 180 || die "node still not Ready after rollback — check containerd: journalctl -u k3s | grep containerd"
  "$KUBECTL" get node
  ok "rollback done (flannel-only)"
}

remove_old_thick_multus() {
  echo "=== Remove broken / thick Multus leftovers ==="
  "$KUBECTL" -n kube-system delete ds kube-multus-ds --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete sa multus --ignore-not-found 2>/dev/null || true
  rm -f /etc/cni/net.d/00-multus.conf 2>/dev/null || true
  if [[ -f "${K3S_CNI_CONF}/00-multus.conflist" ]]; then
    # Keep a live Multus primary if the chart already owns it.
    if ! multus_healthy; then
      mv -f "${K3S_CNI_CONF}/00-multus.conflist" \
        "${K3S_CNI_CONF}/00-multus.conflist.prechart.bak"
    fi
  fi
  [[ -f "${K3S_CNI_CONF}/10-flannel.conflist" ]] || die "missing ${K3S_CNI_CONF}/10-flannel.conflist"
  ok "old thick Multus cleared; flannel present"
}

fix_inotify() {
  sysctl -w fs.inotify.max_user_instances=8192 >/dev/null
  sysctl -w fs.inotify.max_user_watches=524288 >/dev/null
  if [[ ! -f /etc/sysctl.d/99-inotify.conf ]]; then
    printf 'fs.inotify.max_user_instances=8192\nfs.inotify.max_user_watches=524288\n' \
      > /etc/sysctl.d/99-inotify.conf
  fi
  ok "inotify"
}

install_rke2_multus() {
  [[ -f "${CHART_YAML}" ]] || die "missing ${CHART_YAML}"
  echo "=== Install rke2-multus HelmChart (k3s paths) ==="
  "$KUBECTL" apply -f "${CHART_YAML}"
  echo "waiting for HelmChart job / Multus pods..."
  local i=0
  while (( i < 60 )); do
    if "$KUBECTL" -n kube-system get pods 2>/dev/null | grep -qiE 'multus.*Running'; then
      break
    fi
    sleep 5
    i=$((i + 1))
  done
  "$KUBECTL" -n kube-system get pods | grep -i multus || true
  if ! "$KUBECTL" -n kube-system get pods 2>/dev/null | grep -qiE 'multus.*Running'; then
    "$KUBECTL" -n kube-system get helmchart,jobs,pods | head -40 || true
    die "Multus pods not Running — check HelmChart status"
  fi
  ok "Multus pod(s) Running"
}

ensure_sriov_binary() {
  if [[ -x "${K3S_CNI_BIN}/sriov" ]]; then
    ok "sriov already in ${K3S_CNI_BIN}"
    return 0
  fi
  if [[ ! -x "${OPT_CNI_BIN}/sriov" ]]; then
    warn "no sriov binary in ${OPT_CNI_BIN} or ${K3S_CNI_BIN} — Multus primary is fine; VF attach needs Phase-1 later"
    return 0
  fi
  cp -f "${OPT_CNI_BIN}/sriov" "${K3S_CNI_BIN}/sriov"
  chmod +x "${K3S_CNI_BIN}/sriov"
  if [[ -x "${OPT_CNI_BIN}/multus" && ! -x "${K3S_CNI_BIN}/multus" ]]; then
    cp -f "${OPT_CNI_BIN}/multus" "${K3S_CNI_BIN}/multus"
    chmod +x "${K3S_CNI_BIN}/multus"
  fi
  ok "sriov copied into ${K3S_CNI_BIN}"
}

verify_cni_layout() {
  echo "=== k3s CNI conf dir ==="
  ls -la "${K3S_CNI_CONF}"
  # Require a live Multus primary, not only *.bak names.
  if [[ -f "${K3S_CNI_CONF}/00-multus.conflist" ]] || [[ -f "${K3S_CNI_CONF}/00-multus.conf" ]]; then
    ok "live Multus primary config present"
  elif [[ -d "${K3S_CNI_CONF}/multus.d" ]]; then
    warn "multus.d present but no 00-multus.conflist — chart may still be writing; check after pods are Ready"
  else
    warn "no live Multus conf in ${K3S_CNI_CONF} yet"
  fi
}

maybe_restart_k3s() {
  if [[ "${RESTART_K3S}" != "1" ]]; then
    ok "not restarting k3s (set RESTART_K3S=1 only if CNI conf was not picked up)"
    return 0
  fi
  echo "=== RESTART_K3S=1 — restarting k3s once (no auto-rollback) ==="
  systemctl restart k3s
  sleep 25
  wait_node_ready "post-multus-restart" 180 || \
    die "node NotReady after k3s restart. Do NOT re-run this script. Fix containerd/k3s, then: systemctl status k3s; journalctl -u k3s | grep containerd"
}

stable_watch() {
  echo "=== Brief Ready watch ${READY_WATCH_S}s (no auto-rollback) ==="
  local end=$((SECONDS + READY_WATCH_S))
  local flaps=0
  while (( SECONDS < end )); do
    if ! node_ready; then
      flaps=$((flaps + 1))
      warn "node NotReady during watch (flap ${flaps}) — waiting; will not rollback"
      if ! wait_node_ready "watch-recovery" 120; then
        die "node stayed NotReady. Manual recovery only — do not re-run Multus. See docs/hardware/multus-k3s.md"
      fi
    fi
    sleep 5
  done
  ok "node Ready after watch (${flaps} transient flaps)"
}

optional_sriov_smoke() {
  local got
  got="$("$KUBECTL" get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/mlnx_sriov}' 2>/dev/null || true)"
  if [[ -z "${got}" || "${got}" == "0" ]]; then
    warn "nvidia.com/mlnx_sriov not allocatable — skip VF smoke; Multus install still OK"
    return 0
  fi
  echo "=== optional SR-IOV smoke (no rollback on failure) ==="
  "$KUBECTL" get net-attach-def host-vf10 -n default >/dev/null 2>&1 || \
    "$KUBECTL" apply -f "${ROOT}/config/samples/vf-sf-ping/02-host-nad.yaml"

  "$KUBECTL" delete pod multus-sriov-smoke -n default --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: multus-sriov-smoke
  namespace: default
  annotations:
    k8s.v1.cni.cncf.io/networks: '[{"name":"host-vf10","namespace":"default","interface":"net1"}]'
spec:
  containers:
  - name: net
    image: nicolaka/netshoot:latest
    command: ["sleep", "120"]
    securityContext:
      privileged: true
    resources:
      requests:
        nvidia.com/mlnx_sriov: "1"
      limits:
        nvidia.com/mlnx_sriov: "1"
EOF
  if ! "$KUBECTL" wait --for=condition=Ready pod/multus-sriov-smoke -n default --timeout=180s; then
    "$KUBECTL" describe pod multus-sriov-smoke -n default | sed -n '/Events:/,$p' || true
    "$KUBECTL" delete pod multus-sriov-smoke -n default --ignore-not-found --wait=false
    warn "smoke pod not Ready — Multus primary may still be fine; not rolling back"
    return 0
  fi
  if ! "$KUBECTL" exec multus-sriov-smoke -n default -- ip -br link | grep -q net1; then
    warn "smoke pod has no net1 — not rolling back"
    "$KUBECTL" delete pod multus-sriov-smoke -n default --ignore-not-found --wait=false
    return 0
  fi
  ok "smoke: Multus attached net1 (SR-IOV)"
  "$KUBECTL" delete pod multus-sriov-smoke -n default --ignore-not-found --wait=true
}

main() {
  need_root
  unset KUBECONFIG || true
  cd "$ROOT"

  if [[ "${1:-}" == "rollback" ]]; then
    rollback
    exit 0
  fi

  echo "=== platform-fix-multus (rke2-multus / k3s official paths) ==="
  node_ready || die "node not Ready — fix k3s/flannel first; do not install Multus on a sick node"
  "$KUBECTL" get node

  if [[ "${FORCE_MULTUS_REINSTALL}" != "1" && "${SKIP_IF_HEALTHY}" == "1" ]] && multus_healthy; then
    ok "Multus already healthy — leaving k3s alone"
    "$KUBECTL" -n kube-system get pods | grep -i multus || true
    "$KUBECTL" get crd network-attachment-definitions.k8s.cni.cncf.io >/dev/null
    cat <<'EOF'

PASS: Multus already present. No k3s restart, no rollback.

To reinstall deliberately:
  FORCE_MULTUS_REINSTALL=1 bash ./scripts/platform/fix-multus-k3s.sh

Manual rollback only:
  bash ./scripts/platform/fix-multus-k3s.sh rollback

EOF
    exit 0
  fi

  fix_inotify
  remove_old_thick_multus
  install_rke2_multus
  ensure_sriov_binary
  verify_cni_layout
  maybe_restart_k3s
  stable_watch
  optional_sriov_smoke

  cat <<'EOF'

PASS: Multus on k3s installed.

Notes:
  - This script does not auto-rollback (that wedged containerd on dh5).
  - k3s was not restarted unless RESTART_K3S=1.
  - Manual rollback: bash ./scripts/platform/fix-multus-k3s.sh rollback

EOF
}

main "$@"
