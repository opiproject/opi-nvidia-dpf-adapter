#!/usr/bin/env bash
# Lab patches for openshift-dpu-operator/dpu-daemon (step 7 durability).
#
# 1) runAsUser: 0 — image is USER 65532; k3s /opt/cni/bin is root-owned, so
#    the daemon CrashLoops copying dpu-cni unless it runs as root.
# 2) hostPath /opt/cni → /opt/cni and k3s CNI dir → same path in the pod.
#    Multus passes CNI_PATH=/opt/cni/bin:... into dpu-cni → daemon IPAM.
#    The stock template mounts host CniDir only at /var/lib/cni, so
#    whereabouts in host /opt/cni/bin is invisible inside the pod.
#
# Idempotent. Operator does not update an existing DaemonSet template from
# bindata, so these patches stick until the DS is deleted.
#
#   bash ./scripts/platform/patch-dpu-daemon.sh
#   # also invoked from hardware-bringup and verify-parity
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
NS="${DPU_OPERATOR_NS:-openshift-dpu-operator}"
OPT_CNI="${OPT_CNI:-/opt/cni}"
K3S_CNI="${K3S_CNI:-/var/lib/rancher/k3s/data/cni}"

log() { printf '+ %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

command -v "$KUBECTL" >/dev/null || die "missing kubectl"

wait_for_ds() {
  local deadline=$((SECONDS + 180))
  log "waiting for DaemonSet ${NS}/dpu-daemon"
  while (( SECONDS < deadline )); do
    "$KUBECTL" -n "$NS" get ds dpu-daemon >/dev/null 2>&1 && return 0
    sleep 5
  done
  die "DaemonSet ${NS}/dpu-daemon not found"
}

patch_run_as_root() {
  local uid
  log "patch dpu-daemon runAsUser=0"
  "$KUBECTL" -n "$NS" patch ds dpu-daemon --type=strategic -p '{
    "spec": {"template": {"spec": {"containers": [{
      "name": "dpu-daemon",
      "securityContext": {"runAsUser": 0, "runAsNonRoot": false}
    }]}}}
  }'
  uid="$("$KUBECTL" -n "$NS" get ds dpu-daemon \
    -o jsonpath='{.spec.template.spec.containers[0].securityContext.runAsUser}')"
  [[ "$uid" == "0" ]] || die "dpu-daemon runAsUser is ${uid:-unset}, want 0"
}

has_volume() {
  local name="$1"
  "$KUBECTL" -n "$NS" get ds dpu-daemon \
    -o jsonpath='{range .spec.template.spec.volumes[*]}{.name}{"\n"}{end}' \
    | grep -qx "$name"
}

patch_cni_hostpaths() {
  if has_volume host-opt-cni && has_volume host-k3s-cni; then
    log "dpu-daemon already has host-opt-cni and host-k3s-cni volumes"
    return 0
  fi
  log "patch dpu-daemon CNI hostPaths (${OPT_CNI}, ${K3S_CNI})"
  # Add only missing volumes/mounts (json patch fails if path already exists).
  local patches='['
  local first=1
  add() {
    if [[ $first -eq 1 ]]; then first=0; else patches+=','; fi
    patches+="$1"
  }
  if ! has_volume host-opt-cni; then
    add "{\"op\":\"add\",\"path\":\"/spec/template/spec/volumes/-\",\"value\":{\"name\":\"host-opt-cni\",\"hostPath\":{\"path\":\"${OPT_CNI}\",\"type\":\"Directory\"}}}"
    add "{\"op\":\"add\",\"path\":\"/spec/template/spec/containers/0/volumeMounts/-\",\"value\":{\"name\":\"host-opt-cni\",\"mountPath\":\"${OPT_CNI}\"}}"
  fi
  if ! has_volume host-k3s-cni; then
    add "{\"op\":\"add\",\"path\":\"/spec/template/spec/volumes/-\",\"value\":{\"name\":\"host-k3s-cni\",\"hostPath\":{\"path\":\"${K3S_CNI}\",\"type\":\"DirectoryOrCreate\"}}}"
    add "{\"op\":\"add\",\"path\":\"/spec/template/spec/containers/0/volumeMounts/-\",\"value\":{\"name\":\"host-k3s-cni\",\"mountPath\":\"${K3S_CNI}\"}}"
  fi
  patches+=']'
  [[ "$patches" != "[]" ]] || return 0
  "$KUBECTL" -n "$NS" patch ds dpu-daemon --type=json -p="$patches"
  has_volume host-opt-cni && has_volume host-k3s-cni \
    || die "host-opt-cni / host-k3s-cni volumes missing after patch"
}

wait_for_ds
patch_run_as_root
patch_cni_hostpaths
"$KUBECTL" -n "$NS" rollout status ds/dpu-daemon --timeout=180s
log "verify whereabouts visible at CNI_PATH inside daemon (ok if binary not installed yet)"
"$KUBECTL" -n "$NS" exec ds/dpu-daemon -- ls -la "${OPT_CNI}/bin/whereabouts" 2>/dev/null \
  || log "whereabouts not in ${OPT_CNI}/bin yet — run make platform-install-whereabouts"

echo "OK platform-patch-dpu-daemon"
