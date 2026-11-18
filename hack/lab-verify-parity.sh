#!/usr/bin/env bash
# One lab session for the NVIDIA parity batch.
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
KUBECTL=${KUBECTL:-kubectl}
NS=${NS:-dpf-operator-system}
SFC_NAD=${SFC_NAD:-dpf-operator-system/mybrsfc}
PING_IMAGE=${PING_IMAGE:-registry.k8s.io/e2e-test-images/agnhost:2.45}
EXTERNAL_IP=${EXTERNAL_IP:-1.1.1.1}
CHART_REPO=${CHART_REPO:-https://example.invalid/charts}
CHART_NAME=${CHART_NAME:-parity-fw}
CHART_VERSION=${CHART_VERSION:-0.1.0}
ADAPTER_DIR=${ADAPTER_DIR:-$(cd "$(dirname "$0")/.." && pwd)}
PASS=0
FAIL=0

ok() { echo "PASS  $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL  $*"; FAIL=$((FAIL + 1)); }

need() {
  if "$@" >/dev/null 2>&1; then ok "$*"; else bad "$*"; fi
}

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

if $KUBECTL get dpu -n "$NS" -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' | grep -q Ready; then
  ok "a DPF DPU is Ready"
else
  bad "a DPF DPU is Ready — stop. Bringing a card up installs an OS."
  echo "PASSED=$PASS FAILED=$FAIL"
  exit 1
fi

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

host_crs=$($KUBECTL get dataprocessingunit -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.isDpuSide}{"\n"}{end}' 2>/dev/null | awk 'NF && $2 != "true" {print $1}' || true)
host_cr_count=$(printf '%s' "$host_crs" | grep -c . || true)
dpu_name=$(printf '%s\n' "$host_crs" | grep '^nvidia-bluefield-' | head -n1 || true)
[ -n "$dpu_name" ] || dpu_name=$(printf '%s\n' "$host_crs" | head -n1)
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

dpf_dpu=$($KUBECTL get dpu -n "$NS" --field-selector=status.phase=Ready -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
if [ -z "$dpf_dpu" ]; then
  dpf_dpu=$($KUBECTL get dpu -n "$NS" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
fi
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

echo "== service function chain =="
cat <<EOF | $KUBECTL apply -f - >/dev/null
apiVersion: config.openshift.io/v1
kind: ServiceFunctionChain
metadata:
  name: parity-sfc
  namespace: default
  annotations:
    dpu.nvidia.com/sfc-nad: ${SFC_NAD}
spec:
  networkFunctions:
  - name: parity-fw
    chart:
      repository: ${CHART_REPO}
      name: ${CHART_NAME}
      version: ${CHART_VERSION}
EOF
sleep 5
if $KUBECTL get dpuservice parity-fw -n default >/dev/null 2>&1; then
  ok "SFC emitted DPUService parity-fw"
else
  bad "SFC emitted DPUService parity-fw"
fi
if $KUBECTL get dpuserviceinterface parity-fw-in -n default >/dev/null 2>&1 && $KUBECTL get dpuserviceinterface parity-fw-out -n default >/dev/null 2>&1; then
  ok "SFC emitted in and out interfaces"
else
  bad "SFC emitted in and out interfaces"
fi
pods=$($KUBECTL get pods -A --no-headers 2>/dev/null | grep -c parity-fw || true)
if [ "${pods:-0}" = "0" ]; then
  ok "chart network function did not create an empty-image pod"
else
  bad "chart network function created a pod"
fi

$KUBECTL delete servicefunctionchain parity-sfc -n default --wait=true >/dev/null 2>&1 || true
sleep 5
if [ -n "$dpf_dpu" ] && $KUBECTL get dpuservicechain "opi-default-$dpf_dpu" -n "$NS" >/dev/null 2>&1; then
  ok "default chain returned after the SFC was deleted"
else
  bad "default chain returned after the SFC was deleted"
fi
if $KUBECTL get dpuservice parity-fw -n default >/dev/null 2>&1; then
  bad "SFC delete removed DPUService parity-fw"
else
  ok "SFC delete removed DPUService parity-fw"
fi
$KUBECTL delete pod parity-a -n default --wait=true >/dev/null 2>&1 || true

echo
echo "PASSED=$PASS FAILED=$FAIL"
echo "This script did not delete a DPF DPU and did not change a BFB."
if [ "$FAIL" -ne 0 ]; then exit 1; fi
