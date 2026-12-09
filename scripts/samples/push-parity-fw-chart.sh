#!/usr/bin/env bash
# Package + push lab parity-fw Helm chart to Docker Hub OCI.
#
# Docker Hub only supports user/reponame (no nested paths). Chart lands as:
#   oci://registry-1.docker.io/<user>/parity-fw:<version>
#
#   export REGISTRY=docker.io/sknrao   # or just sknrao
#   docker login -u sknrao             # password/PAT
#   helm registry login registry-1.docker.io -u sknrao   # same PAT (helm ≠ docker creds)
#   bash ./scripts/samples/push-parity-fw-chart.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHART_DIR="${ROOT}/config/samples/parity-fw/charts/parity-fw"
VERSION="${VERSION:-0.1.0}"

# Accept docker.io/sknrao or sknrao
REGISTRY_IN="${REGISTRY:?set REGISTRY e.g. docker.io/sknrao}"
USER_NS="${REGISTRY_IN#docker.io/}"
USER_NS="${USER_NS%%/*}"

need() { command -v "$1" >/dev/null || { echo "missing $1" >&2; exit 1; }; }
need helm

echo "NOTE: if push 401s, run:  helm registry login registry-1.docker.io -u ${USER_NS}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

helm package "${CHART_DIR}" --version "${VERSION}" --app-version "${VERSION}" -d "${TMP}"
PKG="${TMP}/parity-fw-${VERSION}.tgz"
[[ -f "$PKG" ]] || { echo "package missing: $PKG" >&2; exit 1; }

# Push to oci://registry-1.docker.io/<user>  →  repo <user>/parity-fw
OCI_PARENT="oci://registry-1.docker.io/${USER_NS}"
echo "Pushing ${PKG} → ${OCI_PARENT} (repo will be ${USER_NS}/parity-fw:${VERSION})"
helm push "${PKG}" "${OCI_PARENT}"

echo
echo "OK  chart: oci://registry-1.docker.io/${USER_NS}/parity-fw:${VERSION}"
echo "For C7:"
echo "  SFC_NAD=dpf-operator-system/mybrsfc-lab \\"
echo "  CHART_REPO=oci://registry-1.docker.io/${USER_NS} \\"
echo "  CHART_NAME=parity-fw \\"
echo "  CHART_VERSION=${VERSION} \\"
echo "  TENANT_KUBECONFIG=/tmp/dpu-cluster.kubeconfig \\"
echo "    make verify-sfc-chain"
