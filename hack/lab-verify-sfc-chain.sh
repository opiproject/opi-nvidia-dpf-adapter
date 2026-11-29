#!/usr/bin/env bash
# Phase C lab checks (C7): SFC emits the chart service, interfaces, and
# stitched chain; host pods reach each other and the external address
# while that chain has replaced the default; the function pod is reachable
# and can ping out; delete restores the default chain. No empty-image pod
# is created on the host cluster.
#
# Requires a card that is already DPF Ready. Does not reflash or delete a DPU.
# CHART_REPO must be a chart that forwards between its two interfaces.
# The default repository is a placeholder and the traffic checks fail on it.
# TENANT_KUBECONFIG defaults to /tmp/dpu-cluster.kubeconfig.
#
# Optional:
#   SFC_NAD=dpf-operator-system/mybrsfc-lab
#   SFC_NS=dpf-operator-system   # must match host VF / p0 namespace (default chain)
#   CHART_REPO=oci://registry-1.docker.io/sknrao CHART_NAME=parity-fw CHART_VERSION=0.1.0
#   (push first: REGISTRY=docker.io/sknrao make lab-push-parity-fw-chart)
#
# Usage:
#   KUBECTL=kubectl bash hack/lab-verify-sfc-chain.sh
#   make lab-verify-sfc-chain
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/lab-verify-common.sh
. "${SCRIPT_DIR}/lib/lab-verify-common.sh"

echo "== lab-verify-sfc-chain (no BFB change, no DPU delete) =="

require_ready_dpu || exit 1

dpf_dpu=$(lab_dpf_dpu_name)
TENANT_KUBECONFIG=${TENANT_KUBECONFIG:-/tmp/dpu-cluster.kubeconfig}
# Host VFs and p0 live in dpf-operator-system. An SFC in default emits its
# DPUServiceChain there too, and DPF leaves ServiceChainSetReady=False
# (L2 never programs). Keep the OPI SFC next to the default chain.
SFC_NS=${SFC_NS:-$NS}

# Multus on the DPU tenant resolves SFC_NAD there — not on the host API.
# Host-only apply of mybrsfc-lab leaves the NF pod stuck ContainerCreating.
ensure_tenant_sfc_nad() {
  local nad_ns nad_name
  nad_ns=${SFC_NAD%%/*}
  nad_name=${SFC_NAD#*/}
  if [ -z "$nad_ns" ] || [ -z "$nad_name" ] || [ "$nad_ns" = "$SFC_NAD" ]; then
    bad "SFC_NAD is namespace/name (got ${SFC_NAD})"
    return 1
  fi
  if [ ! -r "$TENANT_KUBECONFIG" ]; then
    bad "tenant kubeconfig readable ($TENANT_KUBECONFIG)"
    return 1
  fi
  $KUBECTL --kubeconfig="$TENANT_KUBECONFIG" create namespace "$nad_ns" \
    --dry-run=client -o yaml 2>/dev/null \
    | $KUBECTL --kubeconfig="$TENANT_KUBECONFIG" apply -f - >/dev/null 2>&1 || true
  cat <<EOF | $KUBECTL --kubeconfig="$TENANT_KUBECONFIG" apply -f - >/dev/null
apiVersion: k8s.cni.cncf.io/v1
kind: NetworkAttachmentDefinition
metadata:
  name: ${nad_name}
  namespace: ${nad_ns}
  annotations:
    k8s.v1.cni.cncf.io/resourceName: nvidia.com/bf_sf
spec:
  config: |
    {
      "cniVersion": "0.4.0",
      "name": "${nad_name}",
      "type": "ovs",
      "mtu": 1500,
      "bridge": "br-sfc",
      "interface_type": "dpdk"
    }
EOF
  if $KUBECTL --kubeconfig="$TENANT_KUBECONFIG" get network-attachment-definitions.k8s.cni.cncf.io \
      "$nad_name" -n "$nad_ns" >/dev/null 2>&1; then
    ok "tenant SFC NAD ${nad_ns}/${nad_name}"
    return 0
  fi
  bad "tenant SFC NAD ${nad_ns}/${nad_name}"
  return 1
}

cleanup_sfc() {
  $KUBECTL delete servicefunctionchain parity-sfc -n "$SFC_NS" --wait=false >/dev/null 2>&1 || true
  $KUBECTL delete servicefunctionchain parity-sfc -n default --wait=false >/dev/null 2>&1 || true
  $KUBECTL delete pod parity-sfc-a parity-sfc-b -n default --wait=false >/dev/null 2>&1 || true
}
trap cleanup_sfc EXIT

echo "== tenant SFC NAD =="
ensure_tenant_sfc_nad || true

echo "== host pods for the chain =="
apply_host_dpu_pod parity-sfc-a
apply_host_dpu_pod parity-sfc-b
wait_pod_ready parity-sfc-a || true
wait_pod_ready parity-sfc-b || true
i=0
vf_n=0
while [ "$i" -lt 12 ]; do
  vf_n=$($KUBECTL get dpuserviceinterface -A -l opi.nvidia.com/host-vf=true --no-headers 2>/dev/null | wc -l | tr -d ' ')
  [ "${vf_n:-0}" -ge 2 ] && break
  sleep 5
  i=$((i + 1))
done
if [ "${vf_n:-0}" -ge 2 ]; then
  ok "two host VF interfaces exist before the SFC ($vf_n)"
else
  bad "two host VF interfaces exist before the SFC ($vf_n)"
fi

echo "== service function chain (namespace ${SFC_NS}) =="
cat <<EOF | $KUBECTL apply -f - >/dev/null
apiVersion: config.openshift.io/v1
kind: ServiceFunctionChain
metadata:
  name: parity-sfc
  namespace: ${SFC_NS}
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
i=0
while [ "$i" -lt 12 ]; do
  $KUBECTL get dpuservice parity-fw -n "$SFC_NS" >/dev/null 2>&1 && \
    $KUBECTL get dpuservicechain parity-sfc -n "$SFC_NS" >/dev/null 2>&1 && break
  sleep 5
  i=$((i + 1))
done
if $KUBECTL get dpuservice parity-fw -n "$SFC_NS" >/dev/null 2>&1; then
  ok "SFC emitted DPUService parity-fw"
else
  bad "SFC emitted DPUService parity-fw"
fi
if $KUBECTL get dpuserviceinterface parity-fw-in -n "$SFC_NS" >/dev/null 2>&1 && $KUBECTL get dpuserviceinterface parity-fw-out -n "$SFC_NS" >/dev/null 2>&1; then
  ok "SFC emitted in and out interfaces"
else
  bad "SFC emitted in and out interfaces"
fi
if $KUBECTL get dpuservicechain parity-sfc -n "$SFC_NS" >/dev/null 2>&1; then
  ok "SFC emitted chain parity-sfc"
else
  bad "SFC emitted chain parity-sfc"
fi
# Kick reconcile so overlayChain sees host VFs (pods were created first, but
# the first translate can race before VF CRs exist / before the watch fires).
$KUBECTL annotate servicefunctionchain parity-sfc -n "$SFC_NS" \
  "opi.nvidia.com/stitch-kick=$(date +%s)" --overwrite >/dev/null 2>&1 || true
i=0
stitched=false
while [ "$i" -lt 36 ]; do
  switches=$($KUBECTL get dpuservicechain parity-sfc -n "$SFC_NS" \
    -o jsonpath='{.spec.template.spec.template.spec.switches}' 2>/dev/null || true)
  if printf '%s' "$switches" | grep -q 'opi.nvidia.com/host-vf'; then
    stitched=true
    break
  fi
  sleep 5
  i=$((i + 1))
done
if [ "$stitched" = true ]; then
  ok "chain stitched host VFs through the function"
else
  bad "chain stitched host VFs through the function (still NF-only switches)"
fi
# DPF must Ready the chain before L2 exists (default-ns chains stay Pending).
i=0
chain_ready=false
while [ "$i" -lt 36 ]; do
  if $KUBECTL get dpuservicechain parity-sfc -n "$SFC_NS" \
      -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True; then
    chain_ready=true
    break
  fi
  sleep 5
  i=$((i + 1))
done
if [ "$chain_ready" = true ]; then
  ok "DPUServiceChain parity-sfc Ready"
else
  bad "DPUServiceChain parity-sfc Ready (ServiceChainSet still pending — wrong namespace?)"
fi
if [ -z "$dpf_dpu" ]; then
  bad "default chain yielded while the SFC is applied (no DPU name)"
elif $KUBECTL get dpuservicechain "opi-default-$dpf_dpu" -n "$NS" >/dev/null 2>&1; then
  bad "default chain yielded while the SFC is applied"
else
  ok "default chain yielded while the SFC is applied"
fi

named=$($KUBECTL get pods -A --no-headers 2>/dev/null | grep -c parity-fw || true)
if [ "${named:-0}" = "0" ]; then
  ok "chart network function did not create an empty-image pod on the host"
else
  bad "chart network function created a host pod (name matches=${named:-0})"
fi

# DPF/Argo can take minutes after the DPUService object exists.
echo "== wait for DPUService Ready + tenant NF pod =="
i=0
ds_ready=false
while [ "$i" -lt 60 ]; do
  if $KUBECTL get dpuservice parity-fw -n "$SFC_NS" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True; then
    ds_ready=true
    break
  fi
  sleep 5
  i=$((i + 1))
done
if [ "$ds_ready" = true ]; then
  ok "DPUService parity-fw Ready"
else
  bad "DPUService parity-fw Ready (still pending after wait)"
fi

lab_find_nf_pod() {
  nf_pod=""
  nf_ns=""
  [ -r "$TENANT_KUBECONFIG" ] || return 0
  # Prefer DPF label; fall back to chart app label / release name prefix.
  for _sel in \
      'dpuservice.dpu.nvidia.com/name=parity-fw' \
      'app.kubernetes.io/name=parity-fw'; do
    nf_pod=$($KUBECTL --kubeconfig="$TENANT_KUBECONFIG" get pods -A -l "$_sel" \
      --field-selector=status.phase=Running \
      -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
    nf_ns=$($KUBECTL --kubeconfig="$TENANT_KUBECONFIG" get pods -A -l "$_sel" \
      --field-selector=status.phase=Running \
      -o jsonpath='{.items[0].metadata.namespace}' 2>/dev/null || true)
    [ -n "$nf_pod" ] && return 0
  done
  # Last resort: Argo release name on Kamaji clusters.
  nf_pod=$($KUBECTL --kubeconfig="$TENANT_KUBECONFIG" get pods -A --no-headers 2>/dev/null \
    | awk '/parity-fw/ && $4=="Running" {print $2; exit}')
  nf_ns=$($KUBECTL --kubeconfig="$TENANT_KUBECONFIG" get pods -A --no-headers 2>/dev/null \
    | awk '/parity-fw/ && $4=="Running" {print $1; exit}')
}

i=0
nf_pod=""
nf_ns=""
while [ "$i" -lt 60 ]; do
  lab_find_nf_pod
  [ -n "$nf_pod" ] && break
  sleep 5
  i=$((i + 1))
done
if [ -n "$nf_pod" ]; then
  ok "tenant NF pod Running ($nf_ns/$nf_pod)"
else
  bad "tenant NF pod Running (none found; check Argo app dpu-cluster-*-parity-fw)"
fi

ip_a=$(pod_iface_ip default parity-sfc-a net1 || true)
ip_b=$(pod_iface_ip default parity-sfc-b net1 || true)
if [ -n "$ip_a" ] && [ -n "$ip_b" ] && $KUBECTL exec -n default parity-sfc-b -- ping -c 1 -W 3 -I net1 "$ip_a" >/dev/null 2>&1; then
  ok "pod reaches pod through the function ($ip_a)"
else
  bad "pod reaches pod through the function (${ip_a:-missing} from ${ip_b:-missing})"
fi
# Host-pod external check without -I net1. A net1-sourced ping to the
# public EXTERNAL_IP needs a gateway/NAT on the whereabouts VF subnet
# toward p0; that is a separate lab item, not required to close C7 L2.
if $KUBECTL exec -n default parity-sfc-a -- ping -c 1 -W 3 "$EXTERNAL_IP" >/dev/null 2>&1; then
  ok "pod reaches external ($EXTERNAL_IP)"
else
  bad "pod reaches external ($EXTERNAL_IP)"
fi

nf_ip=""
if [ -n "$nf_pod" ]; then
  # parity-fw puts labAddress on br-fw; fall back to net0 for older charts.
  for _dev in br-fw net0; do
    nf_ip=$($KUBECTL --kubeconfig="$TENANT_KUBECONFIG" exec -n "$nf_ns" "$nf_pod" -- \
      ip -4 -o addr show dev "$_dev" 2>/dev/null | awk 'NR==1 { split($4, a, "/"); print a[1] }')
    [ -n "$nf_ip" ] && break
  done
fi
if [ -n "$nf_ip" ] && $KUBECTL exec -n default parity-sfc-a -- ping -c 1 -W 3 -I net1 "$nf_ip" >/dev/null 2>&1; then
  ok "pod reaches the function ($nf_ip)"
else
  bad "pod reaches the function (${nf_ip:-no function address}; tenant kubeconfig ${TENANT_KUBECONFIG})"
fi
if [ -n "$nf_pod" ] && $KUBECTL --kubeconfig="$TENANT_KUBECONFIG" exec -n "$nf_ns" "$nf_pod" -- ping -c 1 -W 3 "$EXTERNAL_IP" >/dev/null 2>&1; then
  ok "function reaches external ($EXTERNAL_IP)"
else
  bad "function reaches external (${nf_pod:-no function pod})"
fi

$KUBECTL delete servicefunctionchain parity-sfc -n "$SFC_NS" --wait=true >/dev/null 2>&1 || true
i=0
while [ "$i" -lt 36 ]; do
  $KUBECTL get dpuservice parity-fw -n "$SFC_NS" >/dev/null 2>&1 || break
  sleep 5
  i=$((i + 1))
done
i=0
while [ "$i" -lt 24 ]; do
  if [ -n "$dpf_dpu" ] && $KUBECTL get dpuservicechain "opi-default-$dpf_dpu" -n "$NS" >/dev/null 2>&1; then
    break
  fi
  sleep 5
  i=$((i + 1))
done
if [ -n "$dpf_dpu" ] && $KUBECTL get dpuservicechain "opi-default-$dpf_dpu" -n "$NS" >/dev/null 2>&1; then
  ok "default chain returned after the SFC was deleted"
else
  bad "default chain returned after the SFC was deleted"
fi
if $KUBECTL get dpuservice parity-fw -n "$SFC_NS" >/dev/null 2>&1; then
  bad "SFC delete removed DPUService parity-fw"
else
  ok "SFC delete removed DPUService parity-fw"
fi
$KUBECTL delete pod parity-sfc-a parity-sfc-b -n default --wait=false >/dev/null 2>&1 || true

echo "This script did not delete a DPF DPU and did not change a BFB."
lab_verify_summary || exit 1
