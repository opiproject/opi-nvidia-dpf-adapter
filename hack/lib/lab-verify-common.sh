# Shared helpers for lab-verify-*.sh (sourced, not executed).
# Expects the caller to set: KUBECTL (optional), NS (optional).

KUBECTL=${KUBECTL:-kubectl}
NS=${NS:-dpf-operator-system}
SFC_NAD=${SFC_NAD:-dpf-operator-system/mybrsfc}
PING_IMAGE=${PING_IMAGE:-registry.k8s.io/e2e-test-images/agnhost:2.45}
EXTERNAL_IP=${EXTERNAL_IP:-1.1.1.1}
# Default matches make lab-push-parity-fw-chart with REGISTRY=docker.io/sknrao.
# Override when the chart lives elsewhere. example.invalid is intentionally gone.
CHART_REPO=${CHART_REPO:-oci://registry-1.docker.io/sknrao}
CHART_NAME=${CHART_NAME:-parity-fw}
CHART_VERSION=${CHART_VERSION:-0.1.0}
ADAPTER_DIR=${ADAPTER_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}

PASS=0
FAIL=0

ok() { echo "PASS  $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL  $*"; FAIL=$((FAIL + 1)); }

need() {
  if "$@" >/dev/null 2>&1; then ok "$*"; else bad "$*"; fi
}

lab_verify_summary() {
  echo
  echo "PASSED=$PASS FAILED=$FAIL"
  if [ "$FAIL" -ne 0 ]; then
    return 1
  fi
  return 0
}

# Exit 1 if no DPF DPU is Ready. Does not create or delete a DPU.
require_ready_dpu() {
  if $KUBECTL get dpu -n "$NS" -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' | grep -q Ready; then
    ok "a DPF DPU is Ready"
    return 0
  fi
  bad "a DPF DPU is Ready — stop. Bringing a card up installs an OS."
  echo "PASSED=$PASS FAILED=$FAIL"
  return 1
}

# First Ready (or any) DPF DPU name in NS.
lab_dpf_dpu_name() {
  local name
  name=$($KUBECTL get dpu -n "$NS" --field-selector=status.phase=Ready -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  if [ -z "$name" ]; then
    name=$($KUBECTL get dpu -n "$NS" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  fi
  printf '%s' "$name"
}

# Host pod that asks for one openshift.io/dpu device on default-sriov-net.
# extra is an additional metadata label line, or empty.
apply_host_dpu_pod() {
  local name="$1"
  local extra="${2:-}"
  local labels="    app: parity-dpu"
  if [ -n "$extra" ]; then
    labels="${labels}
    ${extra}"
  fi
  cat <<EOF | $KUBECTL apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ${name}
  namespace: default
  labels:
${labels}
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
}

wait_pod_ready() {
  local name="$1"
  local timeout="${2:-180s}"
  if $KUBECTL wait --for=condition=Ready "pod/${name}" -n default --timeout="$timeout" >/dev/null 2>&1; then
    ok "pod ${name} Ready"
    return 0
  fi
  bad "pod ${name} Ready"
  return 1
}

# First IPv4 address on a pod interface, without the prefix length.
pod_iface_ip() {
  local ns="$1" pod="$2" dev="$3"
  $KUBECTL exec -n "$ns" "$pod" -- ip -4 -o addr show dev "$dev" 2>/dev/null \
    | awk 'NR==1 { split($4, a, "/"); print a[1] }'
}

# First host (non-DPU-side) DataProcessingUnit name, preferring nvidia-bluefield-*.
lab_host_dpu_name() {
  local host_crs dpu_name
  host_crs=$($KUBECTL get dataprocessingunit -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.isDpuSide}{"\n"}{end}' 2>/dev/null | awk 'NF && $2 != "true" {print $1}' || true)
  dpu_name=$(printf '%s\n' "$host_crs" | grep '^nvidia-bluefield-' | head -n1 || true)
  [ -n "$dpu_name" ] || dpu_name=$(printf '%s\n' "$host_crs" | head -n1)
  printf '%s' "$dpu_name"
}
