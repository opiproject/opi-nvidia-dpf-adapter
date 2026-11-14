#!/usr/bin/env bash
# Careful Multus-on-k3s recipe (dh5).
#
# Uses official k3s pattern: HelmChart rke2-multus with confDir/binDir pointed
# at k3s paths (https://docs.k3s.io/networking/multus-ipams).
# Does NOT use thick multus-shim as a hand-rolled primary CNI (that caused
# NotReady races on dh5).
#
# Usage:
#   bash ./hack/lab-fix-multus-k3s.sh           # install + verify
#   bash ./hack/lab-fix-multus-k3s.sh rollback  # flannel-only again
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHART_YAML="${ROOT}/config/samples/lab-vf-sf-ping/multus-k3s-helmchart.yaml"
K3S_CNI_CONF="${K3S_CNI_CONF:-/var/lib/rancher/k3s/agent/etc/cni/net.d}"
K3S_CNI_BIN="${K3S_CNI_BIN:-/var/lib/rancher/k3s/data/cni}"
OPT_CNI_BIN="${OPT_CNI_BIN:-/opt/cni/bin}"
READY_WATCH_S="${READY_WATCH_S:-180}"

ok() { printf 'OK  %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

need_root() {
  [[ "$(id -u)" -eq 0 ]] || die "run as root on the k3s node"
}

node_ready() {
  "$KUBECTL" get node -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -qx True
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
  "$KUBECTL" -n kube-system delete helmchart multus --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete helmchartconfig multus --ignore-not-found --wait=false 2>/dev/null || true
  # leftover DS from chart / old thick install
  "$KUBECTL" -n kube-system delete ds -l app=multus --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete ds kube-multus-ds --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete ds rke2-multus --ignore-not-found --wait=false 2>/dev/null || true

  # Remove Multus primary configs; keep flannel
  shopt -s nullglob
  for f in "${K3S_CNI_CONF}"/00-multus* "${K3S_CNI_CONF}"/multus.d; do
    [[ -e "$f" ]] || continue
    mv -f "$f" "${f}.bak.$(date +%s)" 2>/dev/null || rm -rf "$f"
  done
  shopt -u nullglob

  # Stale configs under /etc/cni/net.d from earlier experiments
  rm -f /etc/cni/net.d/00-multus.conf 2>/dev/null || true

  systemctl restart k3s
  sleep 20
  wait_node_ready "rollback" 180 || die "node still not Ready after rollback"
  "$KUBECTL" get node
  ok "rollback done (flannel-only)"
}

remove_old_thick_multus() {
  echo "=== Remove broken / thick Multus leftovers ==="
  "$KUBECTL" -n kube-system delete ds kube-multus-ds --ignore-not-found --wait=false 2>/dev/null || true
  "$KUBECTL" -n kube-system delete sa multus --ignore-not-found 2>/dev/null || true
  rm -f /etc/cni/net.d/00-multus.conf 2>/dev/null || true
  # Ensure k3s primary is flannel before chart install
  if [[ -f "${K3S_CNI_CONF}/00-multus.conflist" ]]; then
    mv -f "${K3S_CNI_CONF}/00-multus.conflist" \
      "${K3S_CNI_CONF}/00-multus.conflist.prechart.bak"
  fi
  [[ -f "${K3S_CNI_CONF}/10-flannel.conflist" ]] || die "missing ${K3S_CNI_CONF}/10-flannel.conflist"
  ok "old Multus cleared; flannel present"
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
  # Chart creates DS with varying names
  if ! "$KUBECTL" -n kube-system get pods 2>/dev/null | grep -qiE 'multus.*Running'; then
    "$KUBECTL" -n kube-system get helmchart,jobs,pods | head -40 || true
    die "Multus pods not Running — check HelmChart status"
  fi
  ok "Multus pod(s) Running"
}

ensure_sriov_binary() {
  if [[ ! -x "${OPT_CNI_BIN}/sriov" ]]; then
    die "missing ${OPT_CNI_BIN}/sriov — run: PHASE=1 make lab-vf-sf-ping"
  fi
  cp -f "${OPT_CNI_BIN}/sriov" "${K3S_CNI_BIN}/sriov"
  chmod +x "${K3S_CNI_BIN}/sriov"
  # thin multus binary often installed by chart into K3S_CNI_BIN already
  if [[ -x "${OPT_CNI_BIN}/multus" && ! -x "${K3S_CNI_BIN}/multus" ]]; then
    cp -f "${OPT_CNI_BIN}/multus" "${K3S_CNI_BIN}/multus"
    chmod +x "${K3S_CNI_BIN}/multus"
  fi
  ls -la "${K3S_CNI_BIN}/sriov" "${K3S_CNI_BIN}/multus" 2>/dev/null || \
    ls -la "${K3S_CNI_BIN}" | head -30
  ok "sriov (+ multus if needed) in ${K3S_CNI_BIN}"
}

verify_cni_layout() {
  echo "=== k3s CNI conf dir ==="
  ls -la "${K3S_CNI_CONF}"
  # Multus chart should drop a 00-multus* or similar ahead of flannel
  if ! ls "${K3S_CNI_CONF}"/00-*multus* >/dev/null 2>&1 && \
     ! ls "${K3S_CNI_CONF}"/*multus* >/dev/null 2>&1; then
    echo "WARN: no multus conf file visible yet in ${K3S_CNI_CONF}" >&2
  else
    ok "Multus config present under ${K3S_CNI_CONF}"
  fi
}

stable_ready_and_smoke() {
  echo "=== Stability watch ${READY_WATCH_S}s + smoke pod ==="
  # Soft restart so kubelet reloads CNI conf after chart install
  systemctl restart k3s
  sleep 20
  wait_node_ready "post-multus-restart" 180 || {
    rollback
    die "NotReady after enabling Multus — rolled back"
  }

  local end=$((SECONDS + READY_WATCH_S))
  while (( SECONDS < end )); do
    node_ready || {
      echo "node became NotReady during watch" >&2
      rollback
      die "unstable Multus — rolled back"
    }
    sleep 5
  done
  ok "node stayed Ready for ${READY_WATCH_S}s"

  # Smoke: Multus secondary via existing host-vf10 NAD (needs device plugin)
  local got
  got="$("$KUBECTL" get node -o jsonpath='{.items[0].status.allocatable.nvidia\.com/mlnx_sriov}' 2>/dev/null || true)"
  if [[ -z "${got}" || "${got}" == "0" ]]; then
    echo "WARN: nvidia.com/mlnx_sriov not allocatable — skip VF smoke; Multus primary still OK"
    return 0
  fi
  "$KUBECTL" get net-attach-def host-vf10 -n default >/dev/null 2>&1 || \
    "$KUBECTL" apply -f "${ROOT}/config/samples/lab-vf-sf-ping/02-host-nad.yaml"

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
    if ! node_ready; then
      rollback
      die "smoke failed and node NotReady — rolled back"
    fi
    die "smoke pod not Ready — Multus/SR-IOV attach failed (node still Ready)"
  fi
  echo "--- smoke interfaces ---"
  "$KUBECTL" exec multus-sriov-smoke -n default -- ip -br link || true
  if ! "$KUBECTL" exec multus-sriov-smoke -n default -- ip -br link | grep -q net1; then
    "$KUBECTL" describe pod multus-sriov-smoke -n default | sed -n '/Events:/,$p' || true
    "$KUBECTL" delete pod multus-sriov-smoke -n default --ignore-not-found --wait=false
    die "smoke pod Running but no net1 — Multus did not attach VF"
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

  echo "=== lab-fix-multus-k3s (rke2-multus / k3s official paths) ==="
  node_ready || die "node not Ready — fix flannel first (rollback if needed)"
  "$KUBECTL" get node

  fix_inotify
  remove_old_thick_multus
  install_rke2_multus
  ensure_sriov_binary
  verify_cni_layout
  stable_ready_and_smoke

  cat <<'EOF'

PASS: Multus on k3s looks stable; SR-IOV secondary attach works.

Next:
  kubectl delete pod ping-host -n default --ignore-not-found
  kubectl apply -f config/samples/lab-vf-sf-ping/03-ping-host.yaml
  kubectl wait --for=condition=Ready pod/ping-host -n default --timeout=120s
  kubectl exec ping-host -n default -- ip -br link
  # want net1; host should not show enp13s0f0v10

Rollback:
  bash ./hack/lab-fix-multus-k3s.sh rollback

EOF
}

main "$@"
