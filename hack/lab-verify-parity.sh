#!/usr/bin/env bash
# One lab session for the NVIDIA parity batch: host fixes, then the three
# phase scripts (detection / vf-attach / sfc-chain).
#
# Run on the x86 host, as root, against a card that is already DPF Ready.
# This script does not delete a DPF DPU and does not change a BFB, so it
# does not install a new OS and does not reboot the host.
#
# Usage:
#   KUBECTL=kubectl bash hack/lab-verify-parity.sh
#
# Optional:
#   SFC_NAD=dpf-operator-system/mybrsfc-lab   # dh5 stock mybrsfc has no IPAM pool
#   PING_IMAGE=registry.k8s.io/e2e-test-images/agnhost:2.45
#   EXTERNAL_IP=1.1.1.1
#   CHART_REPO=https://example.invalid/charts CHART_NAME=parity-fw CHART_VERSION=0.1.0
#
# Before this visit, off the testbed:
#   - operator image = PR 7 + PR 8 + hack/lab-u4-ready-only.patch (lab image only; do not push U4)
#   - adapter image = this batch
#   - confirm the DPF DPU is already Ready. If it is not, stop.
# This visit does not create a DPUCluster, change a BFB URL, or strip kubelet config.
# Those are a separate window (H1–H3). H3 primary: DPUFlavor on-BF timer;
# break-glass: make lab-strip-bf-kubelet-config.
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/lab-verify-common.sh
. "${SCRIPT_DIR}/lib/lab-verify-common.sh"

echo "== parity session (no BFB change, no DPU delete) =="

# Durable step-7 host deps (idempotent). Skip with SKIP_LAB_HOST_FIXES=1.
# Must be root: the install writes /opt/cni/bin. Continuing without it
# reproduces the whereabouts / CNI_PATH failures.
if [ "${SKIP_LAB_HOST_FIXES:-0}" = "1" ]; then
  echo "+ SKIP_LAB_HOST_FIXES=1 — not installing whereabouts or patching dpu-daemon"
elif [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: re-run as root so whereabouts and the dpu-daemon mounts are applied."
  echo "Or set SKIP_LAB_HOST_FIXES=1 if this host is already patched."
  exit 1
else
  echo "== lab host fixes (whereabouts + dpu-daemon mounts) =="
  bash "${ADAPTER_DIR}/hack/lab-install-whereabouts.sh" || {
    bad "lab-install-whereabouts"
    echo "PASSED=$PASS FAILED=$FAIL"
    exit 1
  }
  bash "${ADAPTER_DIR}/hack/lab-patch-dpu-daemon.sh" || {
    bad "lab-patch-dpu-daemon"
    echo "PASSED=$PASS FAILED=$FAIL"
    exit 1
  }
  # Same selection as the Ready check below. A nested jsonpath filter
  # returns empty on a healthy host CR and would bounce every run.
  host_name=$($KUBECTL get dataprocessingunit -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.isDpuSide}{"\n"}{end}' 2>/dev/null | awk 'NF && $2 != "true" {print $1; exit}' || true)
  ready_now=""
  if [ -n "$host_name" ]; then
    ready_now=$($KUBECTL get dataprocessingunit "$host_name" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  fi
  if [ -z "$host_name" ]; then
    echo "WARN: no host DataProcessingUnit — not bouncing VSP or dpu-daemon"
  elif [ "$ready_now" != "True" ]; then
    echo "+ DataProcessingUnit ${host_name} Ready!=True ($ready_now) — bouncing VSP + dpu-daemon so Ping redials"
    $KUBECTL -n opi-nvidia-dpf-adapter-system delete pod -l app.kubernetes.io/component=vsp --wait=true >/dev/null 2>&1 || true
    $KUBECTL -n openshift-dpu-operator delete pod -l app=dpu-daemon --wait=true >/dev/null 2>&1 || true
    echo "+ waiting up to 120s for DataProcessingUnit Ready"
    i=0
    while [ "$i" -lt 24 ]; do
      ready_now=$($KUBECTL get dataprocessingunit "$host_name" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
      [ "$ready_now" = "True" ] && break
      sleep 5
      i=$((i + 1))
    done
    if [ "$ready_now" != "True" ]; then
      echo "WARN: DataProcessingUnit Ready still ${ready_now:-missing} after bounce"
    fi
  fi
fi

require_ready_dpu || exit 1

phase_fail=0
for phase in lab-verify-detection.sh lab-verify-vf-attach.sh lab-verify-sfc-chain.sh; do
  echo
  echo "== runner: ${phase} =="
  if bash "${SCRIPT_DIR}/${phase}"; then
    ok "runner ${phase}"
  else
    bad "runner ${phase}"
    phase_fail=1
  fi
done

echo
echo "PASSED=$PASS FAILED=$FAIL"
echo "This script did not delete a DPF DPU and did not change a BFB."
if [ "$FAIL" -ne 0 ] || [ "$phase_fail" -ne 0 ]; then exit 1; fi
