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

# Host-side DataProcessingUnit names (isDpuSide is omitted when false).
host_cr_names() {
  "$KUBECTL" get dataprocessingunit -A \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.isDpuSide}{"\n"}{end}' 2>/dev/null \
    | awk 'NF && $2 != "true" {print $1}' || true
}

# Dockerfile.daemon is USER 65532. On k3s the daemon writes dpu-cni into
# host /opt/cni/bin (root-owned, mode 755). privileged does not change the
# uid, so the container CrashLoops. The operator does not update a DaemonSet
# that already exists, so this patch holds until that DaemonSet is deleted.
ensure_daemon_runs_as_root() {
  local ns="${DPU_OPERATOR_NS:-openshift-dpu-operator}" deadline=$((SECONDS + 180)) uid
  log "waiting for DaemonSet ${ns}/dpu-daemon"
  while (( SECONDS < deadline )); do
    "$KUBECTL" -n "$ns" get ds dpu-daemon >/dev/null 2>&1 && break
    sleep 5
  done
  "$KUBECTL" -n "$ns" get ds dpu-daemon >/dev/null 2>&1 \
    || die "DaemonSet ${ns}/dpu-daemon not found"
  "$KUBECTL" -n "$ns" patch ds dpu-daemon --type=strategic -p '{
    "spec": {"template": {"spec": {"containers": [{
      "name": "dpu-daemon",
      "securityContext": {"runAsUser": 0, "runAsNonRoot": false}
    }]}}}
  }'
  uid="$("$KUBECTL" -n "$ns" get ds dpu-daemon \
    -o jsonpath='{.spec.template.spec.containers[0].securityContext.runAsUser}')"
  [[ "$uid" == "0" ]] || die "dpu-daemon runAsUser is ${uid:-unset}, want 0"
  log "dpu-daemon runs as uid 0 so it can install dpu-cni"
}

# NFD turns labels.dpu into feature.node.kubernetes.io/dpu; dpu-daemon wants dpu=true.
label_host_dpu_true() {
  local node deadline=$((SECONDS + 180))
  log "waiting for NFD feature label, then setting bare dpu=true"
  while (( SECONDS < deadline )); do
    node="$("$KUBECTL" get nodes -l 'feature.node.kubernetes.io/dpu=true' -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
    if [[ -z "$node" ]]; then
      node="$("$KUBECTL" get nodes -l 'hardware.opiproject.org/profile=nvidia-bluefield' -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
    fi
    if [[ -n "$node" ]]; then
      "$KUBECTL" label node "$node" dpu=true --overwrite
      ok_label="$("$KUBECTL" get node "$node" -o jsonpath='{.metadata.labels.dpu}' 2>/dev/null || true)"
      [[ "$ok_label" == "true" ]] || die "failed to set dpu=true on ${node}"
      log "node ${node} has dpu=true (dpu-daemon should schedule)"
      return 0
    fi
    sleep 5
  done
  die "no BlueField node for dpu=true (NFD feature/profile label missing)"
}

# Hub image may predate detection publish; patch so the daemon can find the card.
ensure_vendorprovider_detection() {
  local det
  det="$("$KUBECTL" get vendorprovider nvidia -o jsonpath='{.spec.detection.pciVendorID}' 2>/dev/null || true)"
  if [[ "$det" == "15b3" ]]; then
    log "VendorProvider/nvidia already has detection"
    return 0
  fi
  log "VendorProvider/nvidia missing detection — patching BlueField-3 PCI IDs"
  "$KUBECTL" patch vendorprovider nvidia --type merge -p '{
    "spec": {
      "detection": {
        "pciVendorID": "15b3",
        "pciDeviceIDs": ["a2dc", "a2dd"],
        "excludePCIDeviceIDs": ["c2d3"],
        "productName": "BlueField-3",
        "platformName": "nvidia-bluefield"
      }
    }
  }'
}

# Wait for exactly one daemon-created host CR carrying the identity annotations
# the DPF mapping requires. Two host CRs for one card stops the run before DPF
# can see both.
wait_for_host_cr() {
  local deadline=$((SECONDS + 900)) names count name missing key val
  while (( SECONDS < deadline )); do
    names="$(host_cr_names)"
    count="$(printf '%s' "$names" | grep -c . || true)"
    if (( count > 1 )); then
      "$KUBECTL" get dataprocessingunit -A >&2 || true
      die "more than one host DataProcessingUnit (${count}). Keep the daemon-created nvidia-bluefield-<serial>-host and delete the other(s), then rerun."
    fi
    if (( count == 1 )); then
      name="$names"
      missing=""
      for key in 'provisioning\.dpu\.nvidia\.com/serial-number' \
                 'provisioning\.dpu\.nvidia\.com/pci-address' \
                 'discovery\.opiproject\.org/product-name' \
                 'dpu\.nvidia\.com/bfb-url'; do
        val="$("$KUBECTL" get dataprocessingunit "$name" -o "jsonpath={.metadata.annotations.${key}}" 2>/dev/null || true)"
        [[ -n "$val" ]] || missing="${missing} ${key//\\/}"
      done
      if [[ -z "$missing" ]]; then
        log "host DataProcessingUnit ${name} has its identity annotations"
        return 0
      fi
      log "host DataProcessingUnit ${name} is waiting on annotations:${missing}"
    else
      log "waiting for dpu-daemon to create the host DataProcessingUnit"
    fi
    sleep 10
  done
  die "no annotated host DataProcessingUnit after 900s. Check: kubectl -n openshift-dpu-operator get pods; kubectl -n opi-nvidia-dpf-adapter-system logs -l app.kubernetes.io/name=opi-nvidia-dpf-adapter --all-containers --tail=50"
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
    log "bring-up through Kamaji, DPUCluster and flavor (stops inside that script before Create)"
    bash ./hack/lab-bringup-pre-create.sh
    # dpu-daemon creates the host DataProcessingUnit. Do not apply
    # config/samples/dataprocessingunit-bf3-lab.yaml as well: the daemon
    # deletes host CRs for this node that it did not create, and DPF would see
    # two DPUs for one card.
    stale="$(host_cr_names | grep -v '^nvidia-bluefield-' || true)"
    [[ -z "$stale" ]] || die "found a hand-applied host DataProcessingUnit: ${stale}. Delete it first (kubectl delete dataprocessingunit ${stale}), then rerun."
    log "labelling the BlueField host dpu=true — dpu-daemon starts, creates the CR, and DPF flashes the card"
    "$KUBECTL" apply -f config/samples/nodefeaturerule-bluefield-dpu.yaml
    # Patch before the label so the first pod is uid 0. Labelling first
    # starts a 65532 pod that CrashLoops on /opt/cni/bin.
    ensure_daemon_runs_as_root
    # NFD prefixes bare keys as feature.node.kubernetes.io/dpu; the daemon
    # selects the bare label dpu=true (same as Intel/Marvell). Copy it.
    label_host_dpu_true
    ensure_vendorprovider_detection
    wait_for_host_cr
  else
    log "DPU exists and is not Ready — waiting, not reapplying the BFB"
    log "$(dpu_phase)"
  fi

  log "waiting up to ${CREATE_TIMEOUT_SEC}s for DPU phase=Ready"
  # On dh5 the BF kubelet stays in DPU Cluster Config until 1.35-only fields
  # are stripped. That must happen as soon as OOB is reachable — not only after
  # Ready (Ready never comes without the strip).
  deadline=$((SECONDS + CREATE_TIMEOUT_SEC))
  next_strip_at=$SECONDS
  while (( SECONDS < deadline )); do
    if dpu_is_ready; then
      break
    fi
    phase_line="$(dpu_phase | tr '\n' '; ')"
    log "$phase_line"
    if [[ -n "${DPU_HOST:-}" && -n "${DPU_PASS:-}" ]] && (( SECONDS >= next_strip_at )); then
      case "$phase_line" in
        *"DPU Cluster Config"*|*"Node Effect Removal"*)
          log "phase needs BF kubelet strip — running lab-strip-bf-kubelet-config on ${DPU_HOST}"
          if make lab-strip-bf-kubelet-config; then
            next_strip_at=$((SECONDS + 300))
          else
            log "strip failed (DPU OOB may not be up yet) — will retry"
            next_strip_at=$((SECONDS + 60))
          fi
          ;;
      esac
    fi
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
[[ "$(host_cr_names | grep -c . || true)" == "1" ]] || {
  "$KUBECTL" get dataprocessingunit -A >&2 || true
  die "expected exactly one host DataProcessingUnit"
}
"$KUBECTL" get dataprocessingunit -A
"$KUBECTL" get dpu -n "$DPF_NS"
"$KUBECTL" -n "$DPF_NS" get dpucluster dpu-cluster-1
"$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" get nodes -o wide
echo "Next: make lab-milestone-02-ping"
