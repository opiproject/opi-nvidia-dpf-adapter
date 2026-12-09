#!/usr/bin/env bash
# Milestone 2 — a dummy pod on the host cluster and a dummy pod on the
# DPU cluster, then ping between them.
#
# Requires milestone 1 (DPU phase=Ready, tenant kubeconfig secret).
# Does not delete a DPU and does not change a BFB.
#
#   make verify-host-dpu-ping
#
# Host pod:  ping-host   net1 10.10.10.2/24
# DPU pod:   DPUService ping-sf  net1 10.10.10.1/24
# Stitch:    DPUServiceInterface pf0vf10-rep + chain vf10-to-ping-sf
#            (dh5 PASS under fail_mode=secure; no manual NORMAL).
#
# Chart must already be at the repoURL in
# config/samples/vf-sf-ping/07-ping-sf-dpuservice.yaml.
# Push once with: REGISTRY=docker.io/<user> make sample-push-ping-sf-chart
#
# Guide: docs/user-guide-milestones.md
# Do not use make verify-vf-sf-ping-legacy (legacy Multus ping-dpu path).
set -euo pipefail

ADAPTER_DIR="${ADAPTER_DIR:-$(cd "$(dirname "$0")/../.." && pwd)}"
DIR="${ADAPTER_DIR}/config/samples/vf-sf-ping"
DPF_NS="${DPF_NS:-dpf-operator-system}"
KUBECTL="${KUBECTL:-kubectl}"
TENANT_KUBECONFIG="${TENANT_KUBECONFIG:-/tmp/dpu-cluster.kubeconfig}"
HOST_IP="${HOST_IP:-10.10.10.2}"
DPU_IP="${DPU_IP:-10.10.10.1}"
# The Multus chart (multus-k3s-helmchart.yaml) sets binDir to K3S_CNI_BIN, but
# 01-sriov-cni.yaml installs sriov into OPT_CNI_BIN. Multus looks for the
# delegate in binDir, so the sriov binary must be copied there.
OPT_CNI_BIN="${OPT_CNI_BIN:-/opt/cni/bin}"
K3S_CNI_BIN="${K3S_CNI_BIN:-/var/lib/rancher/k3s/data/cni}"

log() { printf '+ %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

cd "$ADAPTER_DIR"

phase="$(${KUBECTL} get dpu -n "$DPF_NS" -o jsonpath='{range .items[*]}{.status.phase}{"\n"}{end}' 2>/dev/null || true)"
echo "$phase" | grep -q '^Ready$' || die "milestone 1 is not done (DPF DPU phase: ${phase:-missing})"

log "tenant kubeconfig"
"$KUBECTL" -n "$DPF_NS" get secret dpu-cluster-1-admin-kubeconfig \
  -o jsonpath='{.data.admin\.conf}' | base64 -d >"$TENANT_KUBECONFIG"
[[ -s "$TENANT_KUBECONFIG" ]] || die "empty tenant kubeconfig"

log "host SR-IOV plugin, CNI, and NAD (idempotent)"
"$KUBECTL" apply -f "${DIR}/00-sriov-device-plugin.yaml"
"$KUBECTL" apply -f "${DIR}/01-sriov-cni.yaml"
"$KUBECTL" -n sriov-device-plugin rollout status ds/kube-sriov-device-plugin --timeout=180s
"$KUBECTL" -n sriov-device-plugin rollout status ds/kube-sriov-cni --timeout=180s

# The init container has copied sriov into OPT_CNI_BIN. Multus runs delegates
# from K3S_CNI_BIN, so copy it there too. Needs root on the host (run this on
# dh5). Without it the ping-host pod fails with "failed to find plugin sriov".
[[ -x "${OPT_CNI_BIN}/sriov" ]] || die "no ${OPT_CNI_BIN}/sriov after kube-sriov-cni rollout"
log "copy sriov CNI to ${K3S_CNI_BIN} for Multus"
cp -f "${OPT_CNI_BIN}/sriov" "${K3S_CNI_BIN}/sriov" \
  || die "could not copy sriov to ${K3S_CNI_BIN} (run as root on the host)"
chmod +x "${K3S_CNI_BIN}/sriov"
[[ -x "${K3S_CNI_BIN}/sriov" ]] || die "${K3S_CNI_BIN}/sriov is not executable"

"$KUBECTL" apply -f "${DIR}/02-host-nad.yaml"

log "host dummy pod ping-host"
"$KUBECTL" apply -f "${DIR}/03-ping-host.yaml"
"$KUBECTL" wait --for=condition=Ready pod/ping-host -n default --timeout=180s

log "DPU-cluster NAD and VF representor"
"$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" apply -f "${DIR}/04a-dpu-nad-mybrsfc-ovs.yaml"
"$KUBECTL" apply -f "${DIR}/05-vf-interface.yaml"

log "DPU dummy DPUService ping-sf and chain vf10-to-ping-sf"
"$KUBECTL" apply -f "${DIR}/07-ping-sf-dpuservice.yaml"
"$KUBECTL" apply -f "${DIR}/08-vf-to-ping-sf-chain.yaml"
"$KUBECTL" wait --for=condition=Ready dpuservice/ping-sf -n default --timeout=300s \
  || die "DPUService ping-sf did not become Ready. Push the chart: REGISTRY=docker.io/<user> make sample-push-ping-sf-chart"

log "wait for the ping-sf pod on the DPU cluster"
dpu_pod=""
for _ in $(seq 1 36); do
  dpu_pod="$("$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" get pods -A -l app=ping-sf \
    --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  dpu_ns="$("$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" get pods -A -l app=ping-sf \
    --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.namespace}' 2>/dev/null || true)"
  [[ -n "$dpu_pod" ]] && break
  sleep 5
done
[[ -n "${dpu_pod:-}" ]] || die "no Running pod with label app=ping-sf on the DPU cluster"

log "addresses"
"$KUBECTL" exec -n default ping-host -- ip addr add "${HOST_IP}/24" dev net1 2>/dev/null || true
"$KUBECTL" exec -n default ping-host -- ip link set net1 up
"$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" exec -n "$dpu_ns" "$dpu_pod" -- \
  ip addr add "${DPU_IP}/24" dev net1 2>/dev/null || true
"$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" exec -n "$dpu_ns" "$dpu_pod" -- \
  ip link set net1 up

echo "== host net1 =="
"$KUBECTL" exec -n default ping-host -- ip -br addr show net1
echo "== dpu net1 (${dpu_ns}/${dpu_pod}) =="
"$KUBECTL" --kubeconfig="$TENANT_KUBECONFIG" exec -n "$dpu_ns" "$dpu_pod" -- ip -br addr show net1

log "ping ${HOST_IP} -> ${DPU_IP}"
"$KUBECTL" exec -n default ping-host -- ping -c 3 -W 2 "$DPU_IP"

echo
echo "OK milestone 2"
echo "host pod ping-host ${HOST_IP}  dpu pod ${dpu_ns}/${dpu_pod} ${DPU_IP}"
echo "objects left in place: ping-host, pf0vf10-rep, ping-sf, vf10-to-ping-sf"
