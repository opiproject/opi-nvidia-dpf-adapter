#!/usr/bin/env bash
# Generate install YAML pinned to a released adapter image.
#
# Writes:
#   dist/install.yaml           — hardware profile (manager + hardware VSP / NFD)
#   dist/install-kind.yaml      — kind/CI mock VSP profile
#   dist/release-notes.env      — IMG / VERSION for CI or release notes
#
# Usage:
#   make release-manifests VERSION=v0.1.0
#   IMG=quay.io/opi/opi-nvidia-dpf-adapter:v0.1.0 bash ./scripts/release/publish-manifests.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

REGISTRY="${REGISTRY:-quay.io/opi}"
IMAGE_NAME="${IMAGE_NAME:-opi-nvidia-dpf-adapter}"
if [[ -z "${VERSION:-}" ]]; then
  VERSION="$(git describe --tags --exact-match 2>/dev/null \
    || git describe --tags --always --dirty 2>/dev/null \
    || echo latest)"
fi
IMG="${IMG:-${REGISTRY}/${IMAGE_NAME}:${VERSION}}"

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }; }
need make

echo "== release manifests =="
echo "  IMG=${IMG}"

make manifests generate kustomize
KUSTOMIZE="${ROOT}/bin/kustomize"
[[ -x "${KUSTOMIZE}" ]] || { echo "missing ${KUSTOMIZE}" >&2; exit 1; }

mkdir -p dist

(
  cd config/manager
  "${KUSTOMIZE}" edit set image "controller=${IMG}"
)
(
  cd config/vsp
  "${KUSTOMIZE}" edit set image "controller=${IMG}"
)

"${KUSTOMIZE}" build config/overlays/hardware > dist/install.yaml
"${KUSTOMIZE}" build config/default > dist/install-kind.yaml

cat > dist/release-notes.env <<EOF
REGISTRY=${REGISTRY}
IMAGE_NAME=${IMAGE_NAME}
VERSION=${VERSION}
IMG=${IMG}
EOF

echo "OK wrote dist/install.yaml (hardware)"
echo "OK wrote dist/install-kind.yaml (kind/mock)"
echo "OK wrote dist/release-notes.env"
echo
echo "Standalone apply (hardware):"
echo "  kubectl apply -f dist/install.yaml"
echo "dpu-operator path: set NvidiaDpfAdapterImage=${IMG}"
