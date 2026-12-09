#!/usr/bin/env bash
# Break-glass SSH strip for Kamaji kubelet 1.35-field skew (H3).
#
# Prefer the on-BF systemd timer delivered by DPUFlavor configFiles
# (config/samples/dpuflavor-bf3-hardware.yaml + FieldMapping). That path needs
# no host SSH. Use this script only when the flavor unit is not on the
# card yet (pre-H3 flash) or the timer failed.
#
# Fields Kamaji may emit that BF kubelet 1.34.x rejects:
#   crashLoopBackOff.maxContainerRestartPeriod
#   imagePullCredentialsVerificationPolicy
#
# Patching the tenant kubelet-config ConfigMap is not durable — Kamaji
# reconciles it. Strip the on-node file and restart kubelet instead.
#
# Usage:
#   DPU_HOST=192.168.122.122 DPU_USER=ubuntu DPU_PASS=ubuntu \
#     ./scripts/bringup/strip-bf-kubelet-config.sh
#    or: make strip-bf-kubelet-config
set -euo pipefail

DPU_HOST="${DPU_HOST:?set DPU_HOST to the BF OOB/InternalIP}"
DPU_USER="${DPU_USER:-ubuntu}"
DPU_PASS="${DPU_PASS:-}"
# shellcheck disable=SC2206
SSH_OPTS=(${SSH_OPTS:--o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null})

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }
}
need_cmd ssh
if [[ -n "$DPU_PASS" ]]; then
  if ! command -v sshpass >/dev/null 2>&1; then
    echo "missing command: sshpass (install: sudo apt-get install -y sshpass)" >&2
    exit 1
  fi
  RSH=(sshpass -p "$DPU_PASS" ssh "${SSH_OPTS[@]}" "${DPU_USER}@${DPU_HOST}")
else
  RSH=(ssh "${SSH_OPTS[@]}" "${DPU_USER}@${DPU_HOST}")
fi

log() { printf '+ %s\n' "$*"; }

log "stripping 1.35-gated fields on ${DPU_USER}@${DPU_HOST}:/var/lib/kubelet/config.yaml"
"${RSH[@]}" 'sudo python3 -' <<'PY'
import pathlib, re, sys
p = pathlib.Path("/var/lib/kubelet/config.yaml")
if not p.exists():
    print("missing", p, file=sys.stderr)
    sys.exit(1)
text = p.read_text()
orig = text
text = re.sub(r"(?m)^\s*crashLoopBackOff:\s*\n(?:\s+[^\n]*\n)*", "", text)
text = re.sub(r"(?m)^\s*imagePullCredentialsVerificationPolicy:\s*.*\n?", "", text)
if text == orig:
    print("no 1.35-gated fields found; config unchanged")
else:
    bak = p.with_suffix(".yaml.bak-pre-1.35-strip")
    bak.write_text(orig)
    p.write_text(text)
    print("stripped; backup=", bak)
PY

log "restarting kubelet"
"${RSH[@]}" "sudo systemctl restart kubelet && sleep 2 && systemctl is-active kubelet"
log "done — check tenant: kubectl --kubeconfig <admin.conf> get nodes"
echo "note: re-run if Kamaji rewrites config onto the node (H3 flavor timer also retries)."
echo "prefer: DPUFlavor H3 timer (opi-strip-kubelet-1.35); durable upstream fix is newer Kamaji/BFB (#1084 rejected)."
