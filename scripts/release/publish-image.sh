#!/usr/bin/env bash
# Build and push a multi-arch adapter image to a public registry (default Quay).
#
# Usage:
#   make release-image VERSION=v0.1.0
#   REGISTRY=quay.io/opi VERSION=v0.1.0 bash ./scripts/release/publish-image.sh
#
# Optional:
#   IMAGE_NAME=opi-nvidia-dpf-adapter
#   IMG=quay.io/opi/opi-nvidia-dpf-adapter:v0.1.0   # overrides REGISTRY/IMAGE_NAME/VERSION
#   PLATFORMS=linux/amd64,linux/arm64
#   SKIP_PUSH=1   # buildx --load single-arch dry run is not supported; use docker-build instead
#
# Requires: docker buildx, registry login (`docker login quay.io`).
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
PLATFORMS="${PLATFORMS:-linux/amd64,linux/arm64}"

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }; }
need docker
need make

echo "== release image =="
echo "  IMG=${IMG}"
echo "  PLATFORMS=${PLATFORMS}"
echo "  REGISTRY=${REGISTRY} IMAGE_NAME=${IMAGE_NAME} VERSION=${VERSION}"

make check-docker-context
make docker-buildx IMG="${IMG}" PLATFORMS="${PLATFORMS}"

echo
echo "OK published ${IMG}"
echo "Next:"
echo "  make release-manifests IMG=${IMG}"
echo "  # or full: make release VERSION=${VERSION}"
echo "Point dpu-operator NvidiaDpfAdapterImage at this tag (prefer digest)."

if docker buildx imagetools inspect "${IMG}" >/dev/null 2>&1; then
  echo
  echo "== image digest / platforms =="
  docker buildx imagetools inspect "${IMG}" | head -n 50
fi
