#!/usr/bin/env bash
# Package + push lab ping-sf Helm chart to Docker Hub OCI.
#
# Docker Hub only supports user/reponame (no nested paths). Chart lands as:
#   oci://registry-1.docker.io/<user>/ping-sf:<version>
#
#   export REGISTRY=docker.io/sknrao   # or just sknrao
#   docker login -u sknrao             # password/PAT
#   helm registry login registry-1.docker.io -u sknrao   # same PAT (helm ≠ docker creds)
#   bash ./scripts/samples/push-ping-sf-chart.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHART_DIR="${ROOT}/config/samples/vf-sf-ping/charts/ping-sf"
VERSION="${VERSION:-0.1.0}"

# Accept docker.io/sknrao or sknrao
REGISTRY_IN="${REGISTRY:?set REGISTRY e.g. docker.io/sknrao}"
USER_NS="${REGISTRY_IN#docker.io/}"
USER_NS="${USER_NS%%/*}"

need() { command -v "$1" >/dev/null || { echo "missing $1" >&2; exit 1; }; }
need helm

# Helm does not always reuse docker login — login explicitly if possible
if ! helm registry login registry-1.docker.io --help >/dev/null 2>&1; then
  true
fi
echo "NOTE: if push 401s, run:  helm registry login registry-1.docker.io -u ${USER_NS}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

helm package "${CHART_DIR}" --version "${VERSION}" --app-version "${VERSION}" -d "${TMP}"
PKG="${TMP}/ping-sf-${VERSION}.tgz"
[[ -f "$PKG" ]] || { echo "package missing: $PKG" >&2; exit 1; }

# Push to oci://registry-1.docker.io/<user>  →  repo <user>/ping-sf
OCI_PARENT="oci://registry-1.docker.io/${USER_NS}"
echo "Pushing ${PKG} → ${OCI_PARENT} (repo will be ${USER_NS}/ping-sf:${VERSION})"
helm push "${PKG}" "${OCI_PARENT}"

echo
echo "OK  chart: oci://registry-1.docker.io/${USER_NS}/ping-sf:${VERSION}"
echo "In 07-ping-sf-dpuservice.yaml use:"
echo "  repoURL: oci://registry-1.docker.io/${USER_NS}"
echo "  chart: ping-sf"
echo "  version: ${VERSION}"
