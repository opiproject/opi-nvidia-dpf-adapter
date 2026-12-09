#!/usr/bin/env bash
# Break-glass / offline mirror of the LCM Kamaji pin (H1).
#
# Prefer LCM: hardware overlay --ensure-dpu-cluster installs/adopts the same chart
# (config/versions.yaml kamaji.helm + pkg/lifecycle EnsureKamaji). Use this
# script only when bringing Kamaji up without the adapter, or recovering a
# cluster where Helm must be run by hand.
#
# Usage (on lab host with helm + kubectl admin):
#   ./scripts/platform/install-kamaji.sh
#   make platform-kamaji
#
# Chart source matches NVIDIA DPF helmfile (not public clastix index):
#   oci://ghcr.io/nvidia/charts/kamaji version 1.4.0
# Image: ghcr.io/nvidia/kamaji:v1.36.0-26.6.4
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
HELM="${HELM:-helm}"
KAMAJI_NS="${KAMAJI_NS:-kamaji-system}"
KAMAJI_RELEASE="${KAMAJI_RELEASE:-kamaji}"
# NVIDIA DPF deploy/helmfiles/prereqs.yaml
KAMAJI_CHART="${KAMAJI_CHART:-oci://ghcr.io/nvidia/charts/kamaji}"
KAMAJI_CHART_VERSION="${KAMAJI_CHART_VERSION:-1.4.0}"
KAMAJI_IMAGE_REPO="${KAMAJI_IMAGE_REPO:-ghcr.io/nvidia/kamaji}"
KAMAJI_IMAGE_TAG="${KAMAJI_IMAGE_TAG:-v1.36.0-26.6.4}"
STORAGE_CLASS="${STORAGE_CLASS:-local-path}"

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }
}

log() { printf '+ %s\n' "$*"; }

need_cmd "$KUBECTL"
need_cmd "$HELM"

log "checking StorageClass ${STORAGE_CLASS}"
if ! "$KUBECTL" get storageclass "$STORAGE_CLASS" >/dev/null 2>&1; then
  echo "StorageClass ${STORAGE_CLASS} not found." >&2
  echo "k3s usually ships local-path; install local-path-provisioner if missing." >&2
  exit 1
fi

# Known dh5/k3s issue: node may lack control-plane=true. Chart affinity and
# config/samples/dpucluster-kamaji-hardware.yaml keepalived nodeSelector both need it
# (empty/missing → Kamaji/keepalived DESIRED 0). Lab is single-node — label all.
log "ensuring node-role.kubernetes.io/control-plane=true on every node"
while read -r node; do
  [[ -z "${node}" ]] && continue
  val="$("$KUBECTL" get node "${node}" -o jsonpath='{.metadata.labels.node-role\.kubernetes\.io/control-plane}' 2>/dev/null || true)"
  if [[ "${val}" == "true" ]]; then
    log "node/${node} already control-plane=true"
  else
    log "labeling node/${node} node-role.kubernetes.io/control-plane=true (was '${val:-<none>}')"
    "$KUBECTL" label node "${node}" node-role.kubernetes.io/control-plane=true --overwrite
  fi
done < <("$KUBECTL" get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')

if "$KUBECTL" get crd tenantcontrolplanes.kamaji.clastix.io >/dev/null 2>&1; then
  log "Kamaji CRD already present"
else
  log "Kamaji CRD absent — will install chart"
fi

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

# Lab single-node: 1 replica; otherwise DPF prereq values shape
# (deploy/helmfiles/values/kamaji.yaml).
cat >"$TMP" <<EOF
replicas: 1
resources: null
image:
  repository: ${KAMAJI_IMAGE_REPO}
  tag: ${KAMAJI_IMAGE_TAG}
  pullPolicy: Always
affinity:
  nodeAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      nodeSelectorTerms:
        - matchExpressions:
            - key: node-role.kubernetes.io/master
              operator: Exists
        - matchExpressions:
            - key: node-role.kubernetes.io/control-plane
              operator: Exists
tolerations:
  - key: node-role.kubernetes.io/master
    operator: Exists
    effect: NoSchedule
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
kamaji-etcd:
  selfSignedCertificates:
    enabled: true
  certManager:
    enabled: false
  persistentVolumeClaim:
    storageClassName: ${STORAGE_CLASS}
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - key: node-role.kubernetes.io/master
                operator: Exists
          - matchExpressions:
              - key: node-role.kubernetes.io/control-plane
                operator: Exists
  tolerations:
    - key: node-role.kubernetes.io/master
      operator: Exists
      effect: NoSchedule
    - key: node-role.kubernetes.io/control-plane
      operator: Exists
      effect: NoSchedule
  jobs:
    cfssl:
      tag: v1.6.5@sha256:c9018c2ddf0b1f8dbef166057cc751d1becd5c3b0b7014cb9fe06972f725106f
  datastore:
    enabled: true
    annotations:
      helm.sh/resource-policy: keep
    name: default
EOF

log "helm upgrade --install ${KAMAJI_RELEASE} ${KAMAJI_CHART} --version ${KAMAJI_CHART_VERSION}"
"$HELM" upgrade --install "$KAMAJI_RELEASE" "$KAMAJI_CHART" \
  --version "$KAMAJI_CHART_VERSION" \
  --namespace "$KAMAJI_NS" \
  --create-namespace \
  --values "$TMP" \
  --wait --timeout 10m

log "verify CRD + pods"
"$KUBECTL" get crd tenantcontrolplanes.kamaji.clastix.io
"$KUBECTL" -n "$KAMAJI_NS" get pods

echo
echo "Kamaji ready. Next:"
echo "  1) Enable kamaji on DPFOperatorConfig (lab sample / LCM ensure)"
echo "  2) kubectl apply -f config/samples/dpucluster-kamaji-hardware.yaml"
echo "  3) Cut over DPU (delete static cluster + recreate OPI DPU) — see M1 runbook"
echo
echo "BF join note (kubelet 1.34 vs Kamaji 1.35-gated fields):"
echo "  If the DPU kubelet crash-loops after join, run:"
echo "    (H3: lab/mapping DPUFlavor installs on-BF strip timer; break-glass:)"
echo "    DPU_HOST=<oob-ip> DPU_USER=ubuntu make strip-bf-kubelet-config"
echo "  Skew note: clastix/kamaji#1062; auto-strip #1084 was rejected. Chart pin: ${KAMAJI_IMAGE_TAG}."
