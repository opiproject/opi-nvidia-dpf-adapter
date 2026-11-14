#!/usr/bin/env bash
# Package + push lab ping-sf Helm chart to OCI (for DPUService helmChart.source).
#
#   export REGISTRY=docker.io/sknrao
#   bash ./hack/lab-push-ping-sf-chart.sh
#
# Produces: oci://${REGISTRY}/opi-lab-charts/ping-sf:0.1.0
# Then set the same repoURL in 07-ping-sf-dpuservice.yaml and apply.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHART_DIR="${ROOT}/config/samples/lab-vf-sf-ping/charts/ping-sf"
REGISTRY="${REGISTRY:?set REGISTRY e.g. docker.io/sknrao}"
OCI_REPO="${OCI_REPO:-oci://${REGISTRY}/opi-lab-charts}"
VERSION="${VERSION:-0.1.0}"

need() { command -v "$1" >/dev/null || { echo "missing $1" >&2; exit 1; }; }
need helm

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

helm package "${CHART_DIR}" --version "${VERSION}" --app-version "${VERSION}" -d "${TMP}"
PKG="${TMP}/ping-sf-${VERSION}.tgz"
[[ -f "$PKG" ]] || { echo "package missing: $PKG" >&2; exit 1; }

echo "Pushing ${PKG} → ${OCI_REPO}"
helm push "${PKG}" "${OCI_REPO}"

echo
echo "OK  chart at ${OCI_REPO}/ping-sf:${VERSION}"
echo "In 07-ping-sf-dpuservice.yaml use:"
echo "  repoURL: ${OCI_REPO}"
echo "  chart: ping-sf"
echo "  version: ${VERSION}"
