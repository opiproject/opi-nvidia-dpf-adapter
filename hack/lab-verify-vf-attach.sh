#!/usr/bin/env bash
# Phase B lab checks (B8): default chain/p0, dpu-cni, two pods on
# openshift.io/dpu, host VF interface Ready, pod-to-pod and external
# pings, one pod past the VF count stays Pending, delete removes the VF,
# VSP restart keeps held interfaces.
#
# Requires a card that is already DPF Ready. Does not reflash or delete a DPU.
# Host fixes (whereabouts + dpu-daemon mounts) are applied by lab-verify-parity;
# run those first if invoking this script alone.
#
# Usage:
#   KUBECTL=kubectl bash hack/lab-verify-vf-attach.sh
#   make lab-verify-vf-attach
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/lab-verify-common.sh
. "${SCRIPT_DIR}/lib/lab-verify-common.sh"

echo "== lab-verify-vf-attach (no BFB change, no DPU delete) =="

require_ready_dpu || exit 1

dpf_dpu=$(lab_dpf_dpu_name)
if [ -n "$dpf_dpu" ] && $KUBECTL get dpuservicechain "opi-default-$dpf_dpu" -n "$NS" >/dev/null 2>&1; then
  ok "default chain opi-default-$dpf_dpu exists before any pod"
else
  bad "default chain opi-default-$dpf_dpu exists before any pod"
fi
if [ -n "$dpf_dpu" ] && $KUBECTL get dpuserviceinterface "opi-$dpf_dpu-p0" -n "$NS" >/dev/null 2>&1; then
  ok "p0 interface exists"
else
  bad "p0 interface exists"
fi

if [ -x /opt/cni/bin/dpu-cni ] || [ -x /var/lib/cni/bin/dpu-cni ]; then
  ok "dpu-cni is installed"
else
  bad "dpu-cni is installed — dpu-daemon copies it into the host CNI dir when it starts; check its logs (kubectl -n openshift-dpu-operator logs -l app=dpu-daemon) and that Multus reads that dir"
fi

# dpu-cni applies spoofchk, trust, link_state, min_tx_rate, and max_tx_rate only
# when the NAD sets them. The mlx5 VF refuses all five (Operation not permitted),
# so the attach NAD must leave them unset. See docs/configuration.md.
nad_cfg=$($KUBECTL get network-attachment-definitions.k8s.cni.cncf.io default-sriov-net -n default -o jsonpath='{.spec.config}' 2>/dev/null || true)
if [ -z "$nad_cfg" ]; then
  bad "default-sriov-net exists and has a config"
elif printf '%s' "$nad_cfg" | grep -Eq '"(spoofchk|trust|link_state|min_tx_rate|max_tx_rate)"'; then
  bad "default-sriov-net leaves spoofchk, trust, link_state, min_tx_rate, and max_tx_rate unset (the mlx5 VF refuses them)"
else
  ok "default-sriov-net leaves spoofchk, trust, link_state, min_tx_rate, and max_tx_rate unset"
fi

echo "== pod attach (dpu-daemon installs dpu-cni; the check above must pass first) =="
cleanup_extra_pods() {
  $KUBECTL delete pod -n default -l opi.nvidia.com/parity-extra=true --wait=false >/dev/null 2>&1 || true
}
trap cleanup_extra_pods EXIT

apply_host_dpu_pod parity-a
wait_pod_ready parity-a || true
apply_host_dpu_pod parity-b
wait_pod_ready parity-b || true

vf_before=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true --no-headers 2>/dev/null | wc -l | tr -d ' ')
vf_ready=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true -o jsonpath='{range .items[*]}{.status.phase}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' 2>/dev/null || true)
if [ "${vf_before:-0}" != "0" ] && printf '%s\n' "$vf_ready" | grep -Eqw 'Ready|True'; then
  ok "a host VF DPUServiceInterface is Ready ($vf_before)"
else
  bad "a host VF DPUServiceInterface is Ready (count=${vf_before:-0})"
fi

ip_a=$(pod_iface_ip default parity-a net1 || true)
ip_b=$(pod_iface_ip default parity-b net1 || true)
echo "-- VF addresses --"
echo "parity-a net1=${ip_a:-missing} parity-b net1=${ip_b:-missing}"
if [ -n "$ip_a" ] && [ -n "$ip_b" ] && $KUBECTL exec -n default parity-b -- ping -c 1 -W 3 -I net1 "$ip_a" >/dev/null 2>&1; then
  ok "parity-b reaches parity-a on net1 ($ip_a)"
else
  bad "parity-b reaches parity-a on net1 (${ip_a:-missing} from ${ip_b:-missing})"
fi

if $KUBECTL exec -n default parity-a -- ping -c 1 -W 3 "$EXTERNAL_IP" >/dev/null 2>&1; then
  ok "parity-a reaches $EXTERNAL_IP"
else
  bad "parity-a reaches $EXTERNAL_IP (spoof check, trust, link state, and max tx rate may be EPERM; record and continue)"
fi

node=$($KUBECTL get pod parity-a -n default -o jsonpath='{.spec.nodeName}' 2>/dev/null || true)
alloc=$($KUBECTL get node "$node" -o jsonpath='{.status.allocatable.openshift\.io/dpu}' 2>/dev/null || true)
case "$alloc" in
  ''|*[!0-9]*) bad "openshift.io/dpu allocatable on ${node:-unknown} (${alloc:-missing})"; alloc=0 ;;
esac
if [ "${alloc:-0}" -ge 2 ]; then
  extra=$((alloc - 1))
  n=1
  while [ "$n" -le "$extra" ]; do
    apply_host_dpu_pod "parity-extra-$n" 'opi.nvidia.com/parity-extra: "true"'
    n=$((n + 1))
  done
  pending=0
  i=0
  while [ "$i" -lt 18 ]; do
    pending=$($KUBECTL get pods -n default -l opi.nvidia.com/parity-extra=true --no-headers 2>/dev/null | awk '$3=="Pending"{c++} END{print c+0}')
    [ "${pending:-0}" -ge 1 ] && break
    sleep 5
    i=$((i + 1))
  done
  a_ok=false
  b_ok=false
  $KUBECTL get pod parity-a -n default -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True && a_ok=true
  $KUBECTL get pod parity-b -n default -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True && b_ok=true
  dpu_phase=$($KUBECTL get dpu -n "$NS" -o jsonpath='{.items[0].status.phase}' 2>/dev/null || true)
  if [ "${pending:-0}" -ge 1 ] && [ "$a_ok" = true ] && [ "$b_ok" = true ] && [ "$dpu_phase" = "Ready" ]; then
    ok "one pod past ${alloc} VFs stays Pending; parity-a and parity-b stay Ready"
  else
    bad "one pod past ${alloc} VFs stays Pending (pending=${pending:-0}, parity-a=${a_ok}, parity-b=${b_ok}, dpu=${dpu_phase})"
  fi
  $KUBECTL delete pod -n default -l opi.nvidia.com/parity-extra=true --wait=true >/dev/null 2>&1 || true
  # Extras can leave host-VF CRs briefly. Wait until only parity-a/b remain
  # (count==2); otherwise VSP orphan GC on restart drops leftovers and the
  # hold check falsely fails (e.g. 2 -> 1).
  i=0
  vf_before=0
  while [ "$i" -lt 24 ]; do
    vf_before=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true --no-headers 2>/dev/null | wc -l | tr -d ' ')
    [ "${vf_before:-0}" -eq 2 ] && break
    sleep 5
    i=$((i + 1))
  done
  if [ "${vf_before:-0}" -eq 2 ]; then
    ok "host VF interfaces settled to parity-a and parity-b after extras deleted"
  else
    bad "host VF interfaces settled to parity-a and parity-b after extras deleted (count=${vf_before:-0})"
  fi
fi

# Delete parity-b before VSP restart. dpu-daemon caches the BridgePort
# gRPC dial from Init; after a VSP bounce that conn is dead and
# DeleteBridgePort errors are ignored → host-VF CR leak. (Proper fix:
# reconnect-on-error in HostSideManager.)
$KUBECTL delete pod parity-b -n default --wait=true >/dev/null 2>&1 || true
i=0
vf_left=0
while [ "$i" -lt 12 ]; do
  vf_left=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true --no-headers 2>/dev/null | wc -l | tr -d ' ')
  [ "${vf_left:-0}" -eq 1 ] && break
  sleep 5
  i=$((i + 1))
done
if [ "${vf_left:-0}" -lt "${vf_before:-0}" ] && [ "${vf_left:-0}" -eq 1 ]; then
  ok "deleting parity-b removed a host VF interface"
else
  bad "deleting parity-b removed a host VF interface ($vf_before -> $vf_left)"
fi

vsp=$($KUBECTL get pods -A -l app.kubernetes.io/component=vsp -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
vsp_ns=$($KUBECTL get pods -A -l app.kubernetes.io/component=vsp -o jsonpath='{.items[0].metadata.namespace}' 2>/dev/null || true)
held_before=$vf_left
if [ -n "$vsp" ]; then
  $KUBECTL delete pod -n "$vsp_ns" "$vsp" --wait=true >/dev/null 2>&1 || true
  sleep 5
  held_after=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true --no-headers 2>/dev/null | wc -l | tr -d ' ')
  if [ "$held_after" = "$held_before" ] && [ "${held_before:-0}" -eq 1 ]; then
    ok "VSP restart kept interfaces held by pods"
  else
    bad "VSP restart kept interfaces held by pods ($held_before -> $held_after)"
  fi
fi

$KUBECTL delete pod parity-a -n default --wait=true >/dev/null 2>&1 || true

echo "This script did not delete a DPF DPU and did not change a BFB."
lab_verify_summary || exit 1
