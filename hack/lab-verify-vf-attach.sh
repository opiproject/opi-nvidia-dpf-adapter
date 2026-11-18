#!/usr/bin/env bash
# Phase B lab checks (B8): default chain/p0, dpu-cni, two pods on
# openshift.io/dpu, host VF interface, external ping, delete removes VF,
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

echo "== pod attach (dpu-daemon installs dpu-cni; the check above must pass first) =="
cat <<EOF | $KUBECTL apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: parity-a
  namespace: default
  annotations:
    k8s.v1.cni.cncf.io/networks: default-sriov-net
spec:
  containers:
  - name: a
    image: ${PING_IMAGE}
    command: ["sleep", "3600"]
    resources:
      requests:
        openshift.io/dpu: "1"
      limits:
        openshift.io/dpu: "1"
EOF
if $KUBECTL wait --for=condition=Ready pod/parity-a -n default --timeout=180s >/dev/null 2>&1; then
  ok "pod parity-a Ready on openshift.io/dpu"
else
  bad "pod parity-a Ready on openshift.io/dpu"
fi

cat <<EOF | $KUBECTL apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: parity-b
  namespace: default
  annotations:
    k8s.v1.cni.cncf.io/networks: default-sriov-net
spec:
  containers:
  - name: b
    image: ${PING_IMAGE}
    command: ["sleep", "3600"]
    resources:
      requests:
        openshift.io/dpu: "1"
      limits:
        openshift.io/dpu: "1"
EOF
if $KUBECTL wait --for=condition=Ready pod/parity-b -n default --timeout=180s >/dev/null 2>&1; then
  ok "pod parity-b Ready"
else
  bad "pod parity-b Ready"
fi

vf_before=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true --no-headers 2>/dev/null | wc -l | tr -d ' ')
if [ "${vf_before:-0}" != "0" ]; then
  ok "a host VF DPUServiceInterface exists ($vf_before)"
else
  bad "a host VF DPUServiceInterface exists"
fi

if $KUBECTL exec -n default parity-a -- ping -c 1 -W 3 "$EXTERNAL_IP" >/dev/null 2>&1; then
  ok "parity-a reaches $EXTERNAL_IP"
else
  bad "parity-a reaches $EXTERNAL_IP (spoof check, trust, link state, and max tx rate may be EPERM; record and continue)"
fi
echo "-- VF addresses (use these for pod-to-pod) --"
$KUBECTL exec -n default parity-a -- ip -4 addr 2>/dev/null || true
$KUBECTL exec -n default parity-b -- ip -4 addr 2>/dev/null || true

# Delete parity-b before VSP restart. dpu-daemon caches the BridgePort
# gRPC dial from Init; after a VSP bounce that conn is dead and
# DeleteBridgePort errors are ignored → host-VF CR leak. (Proper fix:
# reconnect-on-error in HostSideManager.)
$KUBECTL delete pod parity-b -n default --wait=true >/dev/null 2>&1 || true
sleep 5
vf_left=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true --no-headers 2>/dev/null | wc -l | tr -d ' ')
if [ "${vf_left:-0}" -lt "${vf_before:-0}" ]; then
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
  if [ "$held_after" = "$held_before" ] && [ "${held_before:-0}" != "0" ]; then
    ok "VSP restart kept interfaces held by pods"
  else
    bad "VSP restart kept interfaces held by pods ($held_before -> $held_after)"
  fi
fi

$KUBECTL delete pod parity-a -n default --wait=true >/dev/null 2>&1 || true

echo "This script did not delete a DPF DPU and did not change a BFB."
lab_verify_summary || exit 1
