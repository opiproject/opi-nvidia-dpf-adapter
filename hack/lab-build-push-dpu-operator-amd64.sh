#!/usr/bin/env bash
# Lab-only: amd64 build+push of OPI dpu-operator images (Ubuntu/k3s + buildah 1.23).
#
# Replaces upstream `task build-image-all` on dh5 (multi-arch/qemu + old buildah).
# NVIDIA minimum: dpu-operator, dpu-daemon, network-resources-injector.
#
#   export REGISTRY=docker.io/<user>
#   export DPU_OPERATOR_DIR=~/dpu-operator
#   make lab-build-push-dpu-operator
#
# Do NOT fold into opiproject/dpu-operator SFC PR #8.
set -euo pipefail

REGISTRY="${REGISTRY:?set REGISTRY (e.g. docker.io/sknrao)}"
DPU_OPERATOR_DIR="${DPU_OPERATOR_DIR:-$HOME/dpu-operator}"
CACHE_DIR="${DPU_OPERATOR_TMP:-/tmp/dpu-operator-tmp}/go-cache"

PATH="${PATH:-/usr/bin}"
[[ -d /usr/local/go/bin ]] && PATH="/usr/local/go/bin:${PATH}"
command -v go >/dev/null 2>&1 && PATH="$(go env GOPATH)/bin:${PATH}"
export PATH

need_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "missing: $1" >&2; exit 1; }; }
log() { printf '+ %s\n' "$*"; }

need_cmd buildah
need_cmd go
need_cmd task

[[ -d "${DPU_OPERATOR_DIR}" ]] || { echo "missing DPU_OPERATOR_DIR=${DPU_OPERATOR_DIR}" >&2; exit 1; }
cd "${DPU_OPERATOR_DIR}"
log "cwd=$(pwd) branch=$(git branch --show-current 2>/dev/null || echo '?') REGISTRY=${REGISTRY}"
mkdir -p "${CACHE_DIR}"

# Idempotent buildah 1.23 / non-SELinux host fixes on the lab tree only.
grep -q 'go-cache:/go:z' taskfiles/images.yaml 2>/dev/null && \
  sed -i 's|go-cache:/go:z|go-cache:/go|' taskfiles/images.yaml
grep -q -- '--pull=never' taskfiles/images.yaml 2>/dev/null && \
  sed -i 's/--pull=never/--pull=false/' taskfiles/images.yaml

build_and_push_amd64() {
  local name="$1"
  local dockerfile="$2"

  log "===== BUILD ${name} ====="
  buildah build --tls-verify=false --layers \
    --platform linux/amd64 \
    --build-arg BUILDPLATFORM=linux/amd64 \
    --build-arg TARGETOS=linux \
    --build-arg TARGETARCH=amd64 \
    -v "${CACHE_DIR}:/go" \
    -f "${dockerfile}" \
    -t "localhost/${name}:dev-base-amd64"

  go run tools/incremental/incremental.go \
    -dockerfile "${dockerfile}" \
    -base-uri "localhost/${name}:dev-base-amd64" \
    -output-file "${dockerfile}.inc"

  buildah build --tls-verify=false --layers --pull=false \
    --platform linux/amd64 \
    --build-arg BUILDPLATFORM=linux/amd64 \
    --build-arg TARGETOS=linux \
    --build-arg TARGETARCH=amd64 \
    -v "${CACHE_DIR}:/go" \
    -f "${dockerfile}.inc" \
    -t "localhost/${name}:dev-amd64"

  local img_id
  img_id="$(buildah images -q "localhost/${name}:dev-amd64")"
  [[ -n "${img_id}" ]] || { echo "FAIL: no localhost/${name}:dev-amd64" >&2; exit 1; }

  buildah manifest rm "localhost/${name}:dev-manifest" 2>/dev/null || true
  buildah manifest create "localhost/${name}:dev-manifest"
  buildah manifest add "localhost/${name}:dev-manifest" "${img_id}"
  buildah manifest push --all --tls-verify=false \
    "localhost/${name}:dev-manifest" \
    "docker://${REGISTRY}/${name}:dev"
  log "===== PUSHED ${REGISTRY}/${name}:dev ====="
}

log "host binaries (incremental COPY)"
task build-bin-manager GOARCH=amd64
task build-bin-daemon GOARCH=amd64
task build-bin-network-resources-injector GOARCH=amd64

build_and_push_amd64 dpu-operator Dockerfile
build_and_push_amd64 dpu-daemon Dockerfile.daemon
build_and_push_amd64 network-resources-injector Dockerfile.networkResourcesInjector

log "verify"
fail=0
for img in dpu-operator dpu-daemon network-resources-injector; do
  if buildah pull --tls-verify=false "${REGISTRY}/${img}:dev" >/dev/null 2>&1; then
    echo "OK ${img}"
  else
    echo "MISSING ${img}"
    fail=1
  fi
done
[[ "${fail}" -eq 0 ]] || exit 1
log "done"
