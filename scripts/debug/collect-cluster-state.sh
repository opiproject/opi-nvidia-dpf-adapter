#!/usr/bin/env bash
# Collect host k3s + DPU tenant inventory for lab docs.
#
# Usage (on dh5 as root, after lab is up):
#   bash ./scripts/debug/collect-cluster-state.sh
#   OUT_DIR=/tmp/my-snap bash ./scripts/debug/collect-cluster-state.sh
#
# Writes text files under OUT_DIR (default: working-directory/cluster-state-<timestamp>/).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT_DIR="${OUT_DIR:-${ROOT}/working-directory/cluster-state-${STAMP}}"
HOST_KUBECTL="${KUBECTL:-kubectl}"
TENANT_KC="${TENANT_KUBECONFIG:-/tmp/dpu-cluster.kubeconfig}"

mkdir -p "${OUT_DIR}/host" "${OUT_DIR}/dpu-tenant"
echo "OUT_DIR=${OUT_DIR}"

need_tenant_kc() {
  if [[ ! -s "${TENANT_KC}" ]]; then
    unset KUBECONFIG 2>/dev/null || true
    "${HOST_KUBECTL}" -n dpf-operator-system get secret dpu-cluster-1-admin-kubeconfig \
      -o jsonpath='{.data.admin\.conf}' | base64 -d > "${TENANT_KC}"
  fi
}

dump_cluster() {
  local label="$1"   # host | dpu-tenant
  local kc_args=()
  local dir="${OUT_DIR}/${label}"

  if [[ "${label}" == "dpu-tenant" ]]; then
    kc_args=(--kubeconfig="${TENANT_KC}")
  else
    unset KUBECONFIG 2>/dev/null || true
  fi

  local k=("${HOST_KUBECTL}" "${kc_args[@]}")

  {
    echo "=== ${label} collected ${STAMP} ==="
    echo "kubectl: ${k[*]}"
    "${k[@]}" version 2>&1 || true
  } | tee "${dir}/00-version.txt"

  "${k[@]}" get nodes -o wide 2>&1 | tee "${dir}/01-nodes.txt"
  "${k[@]}" get nodes -o custom-columns=\
NAME:.metadata.name,\
CPU:.status.allocatable.cpu,\
MEM:.status.allocatable.memory,\
MLNX_SRIOV:.status.allocatable.nvidia\\.com/mlnx_sriov,\
BF_SF:.status.allocatable.nvidia\\.com/bf_sf,\
OPI_DPU:.status.allocatable.openshift\\.io/dpu \
    2>&1 | tee "${dir}/01-nodes-allocatable.txt" || true

  "${k[@]}" get ns 2>&1 | tee "${dir}/02-namespaces.txt"
  "${k[@]}" get pods -A -o wide 2>&1 | tee "${dir}/03-pods.txt"
  "${k[@]}" get deploy,ds,sts -A 2>&1 | tee "${dir}/04-workloads.txt"
  "${k[@]}" get svc -A 2>&1 | tee "${dir}/05-services.txt"
  "${k[@]}" get endpoints -A 2>&1 | tee "${dir}/06-endpoints.txt" || true
  "${k[@]}" get cm,secret -A 2>&1 | tee "${dir}/07-cm-secrets-names.txt" || true
  # names only for secrets (no data)
  "${k[@]}" get secret -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,TYPE:.type 2>&1 \
    | tee "${dir}/07-secrets-names-only.txt" || true

  "${k[@]}" get network-attachment-definitions.k8s.cni.cncf.io -A -o yaml 2>&1 \
    | tee "${dir}/08-nads.yaml" || true
  "${k[@]}" get crd 2>&1 | tee "${dir}/09-crds.txt" || true

  # Host-only CRs (skip on tenant — those APIs live on host k3s only)
  if [[ "${label}" == "host" ]]; then
    "${k[@]}" get dpuoperatorconfig,vendorprovider -A 2>&1 | tee "${dir}/10-opi.txt" || true
    "${k[@]}" get dpfoperatorconfig,dpucluster,dpu,dpuflavor -A 2>&1 | tee "${dir}/11-dpf-core.txt" || true
    "${k[@]}" get dpuservice,dpuserviceinterface,dpuservicechain,dpuservicetemplate -A 2>&1 \
      | tee "${dir}/12-dpf-services.txt" || true
    "${k[@]}" get applications.argoproj.io -A 2>&1 | tee "${dir}/13-argo-apps.txt" || true
    "${k[@]}" -n kube-system get helmchart,helmchartconfig 2>&1 | tee "${dir}/14-helmcharts.txt" || true
  else
    echo "skipped (host-only APIs)" | tee "${dir}/10-opi.txt"
    echo "skipped (host-only APIs)" | tee "${dir}/11-dpf-core.txt"
    echo "skipped (host-only APIs)" | tee "${dir}/12-dpf-services.txt"
    echo "skipped (host-only APIs)" | tee "${dir}/13-argo-apps.txt"
    echo "skipped (host-only APIs)" | tee "${dir}/14-helmcharts.txt"
  fi

  # Events (last hour-ish noise — still useful)
  "${k[@]}" get events -A --sort-by=.lastTimestamp 2>&1 | tail -n 200 \
    | tee "${dir}/15-events-tail.txt" || true

  # Compact “who is Running where”
  "${k[@]}" get pods -A --field-selector=status.phase!=Running 2>&1 \
    | tee "${dir}/16-pods-not-running.txt" || true
}

echo "=== Host k3s ==="
dump_cluster host

echo "=== DPU tenant ==="
need_tenant_kc
dump_cluster dpu-tenant

# Host-side network extras (not k8s, but needed for topology docs)
{
  echo "=== host bridges / VFs ${STAMP} ==="
  ip -br link 2>&1 || true
  echo
  bridge link show master br-dpu 2>&1 || true
  echo
  ip -4 addr show br-dpu 2>&1 || true
} | tee "${OUT_DIR}/host/90-host-net.txt"

cat > "${OUT_DIR}/README.md" <<EOF
# Lab cluster state — ${STAMP}

Collected on dh5 by \`scripts/debug/collect-cluster-state.sh\`.

| Dir | Cluster |
|---|---|
| \`host/\` | Host k3s (OPI, DPF control plane, Multus, ping-host) |
| \`dpu-tenant/\` | Kamaji DPU cluster (HBN, ping-dpu, NADs) |

See \`docs/hardware/cluster-state.md\` for what to keep in narrative docs vs raw dumps.
EOF

echo
echo "DONE → ${OUT_DIR}"
echo "Copy into docs or attach to a GOAL paste as needed."
