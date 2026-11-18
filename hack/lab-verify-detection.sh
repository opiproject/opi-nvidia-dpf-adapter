#!/usr/bin/env bash
# Phase A checks on a card that is already DPF Ready: VendorProvider, the
# adapter manager and its one VSP, dpu=true, the daemon-created host
# DataProcessingUnit, Ready/DPFReady, and a daemon restart that keeps the DPU.
#
# The fresh install, where dpu=true is absent until the flavor gate opens,
# is make lab-milestone-01-cluster with ALLOW_OS_INSTALL=1. This script
# does not install an OS.
#
# Does not create a DataProcessingUnit. Refuses to proceed if no DPF DPU is Ready.
# Does not reflash or delete a DPU. It does delete the dpu-daemon pod once.
#
# Usage:
#   KUBECTL=kubectl bash hack/lab-verify-detection.sh
#   make lab-verify-detection
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/lab-verify-common.sh
. "${SCRIPT_DIR}/lib/lab-verify-common.sh"

echo "== lab-verify-detection (no BFB change, no DPU create/delete) =="

require_ready_dpu || exit 1

phase=$($KUBECTL get vendorprovider nvidia -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)
if [ "$phase" = "True" ]; then ok "VendorProvider/nvidia Available"; else bad "VendorProvider/nvidia Available ($phase)"; fi

if $KUBECTL get nodes -l dpu=true --no-headers 2>/dev/null | grep -q .; then
  ok "a node has dpu=true"
else
  bad "a node has dpu=true (labeler sets it after DPUCluster Ready and the flavor; label the host by hand if NFD is absent)"
fi

if $KUBECTL get pods -A -l app=dpu-daemon --no-headers 2>/dev/null | grep -q Running; then
  ok "dpu-daemon is Running"
else
  bad "dpu-daemon is Running"
fi

mgr=$($KUBECTL get pods -A -l control-plane=controller-manager -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' 2>/dev/null || true)
if printf '%s\n' "$mgr" | grep 'opi-nvidia-dpf-adapter-system ' | grep -q ' Running$'; then
  ok "adapter manager is Running"
else
  bad "adapter manager is Running"
fi

vsp_lines=$($KUBECTL get pods -A -l app.kubernetes.io/component=vsp --no-headers 2>/dev/null || true)
vsp_count=$(printf '%s\n' "$vsp_lines" | grep -c . || true)
if [ "$vsp_count" = "1" ] && printf '%s\n' "$vsp_lines" | grep -q '^opi-nvidia-dpf-adapter-system ' && ! printf '%s\n' "$vsp_lines" | grep -q '^openshift-dpu-operator '; then
  ok "one VSP, owned by the adapter"
else
  bad "one VSP, owned by the adapter (found ${vsp_count}: $(printf '%s' "$vsp_lines" | tr '\n' ' '))"
fi

host_crs=$($KUBECTL get dataprocessingunit -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.isDpuSide}{"\n"}{end}' 2>/dev/null | awk 'NF && $2 != "true" {print $1}' || true)
host_cr_count=$(printf '%s' "$host_crs" | grep -c . || true)
dpu_name=$(lab_host_dpu_name)
if [ "$host_cr_count" = "1" ] && [ -n "$dpu_name" ]; then
  ok "exactly one host DataProcessingUnit: $dpu_name"
else
  bad "exactly one host DataProcessingUnit (found $host_cr_count: $(printf '%s' "$host_crs" | tr '\n' ' ')) — delete the extra before anything else"
fi
case "$dpu_name" in
  nvidia-bluefield-*) ok "host DataProcessingUnit was created by dpu-daemon" ;;
  *) bad "host DataProcessingUnit $dpu_name was hand-applied, not created by dpu-daemon" ;;
esac

ready=$($KUBECTL get dataprocessingunit "$dpu_name" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
dpfready=$($KUBECTL get dataprocessingunit "$dpu_name" -o jsonpath='{.status.conditions[?(@.type=="DPFReady")].status}' 2>/dev/null || true)
if [ "$ready" = "True" ]; then ok "DataProcessingUnit Ready"; else bad "DataProcessingUnit Ready ($ready)"; fi
if [ "$dpfready" = "True" ]; then ok "DataProcessingUnit DPFReady"; else bad "DataProcessingUnit DPFReady ($dpfready)"; fi

uid_before=$($KUBECTL get dpu -n "$NS" -o jsonpath='{.items[0].metadata.uid}' 2>/dev/null || true)
pod=$($KUBECTL get pods -A -l app=dpu-daemon -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
pod_ns=$($KUBECTL get pods -A -l app=dpu-daemon -o jsonpath='{.items[0].metadata.namespace}' 2>/dev/null || true)
if [ -n "$pod" ]; then
  $KUBECTL delete pod -n "$pod_ns" "$pod" --wait=true >/dev/null 2>&1 || true
  sleep 5
  uid_after=$($KUBECTL get dpu -n "$NS" -o jsonpath='{.items[0].metadata.uid}' 2>/dev/null || true)
  if [ -n "$uid_before" ] && [ "$uid_before" = "$uid_after" ]; then
    ok "dpu-daemon restart kept DPF DPU uid"
  else
    bad "dpu-daemon restart kept DPF DPU uid"
  fi
  dpfready=$($KUBECTL get dataprocessingunit "$dpu_name" -o jsonpath='{.status.conditions[?(@.type=="DPFReady")].status}' 2>/dev/null || true)
  if [ "$dpfready" = "True" ]; then ok "DPFReady stayed after dpu-daemon restart"; else bad "DPFReady stayed after dpu-daemon restart ($dpfready) — lab image needs hack/lab-u4-ready-only.patch"; fi
fi

echo "This script did not create a DataProcessingUnit and did not change a BFB."
lab_verify_summary || exit 1
