# Releasing the adapter

Publish a versioned multi-arch image (and optional install YAML) for public use.
End users normally install **dpu-operator** and set `NvidiaDpfAdapterImage` to
the released tag — they do not need these scripts.

## Defaults

| Variable | Default |
|----------|---------|
| `REGISTRY` | `quay.io/opi` |
| `IMAGE_NAME` | `opi-nvidia-dpf-adapter` |
| `VERSION` | git tag (`git describe`) or `latest` |
| `IMG` | `$(REGISTRY)/$(IMAGE_NAME):$(VERSION)` |
| `PLATFORMS` | `linux/amd64,linux/arm64` |

Example image: `quay.io/opi/opi-nvidia-dpf-adapter:v0.1.0`.

## One-shot

```sh
docker login quay.io
make release VERSION=v0.1.0
```

That runs:

1. `make release-image` — multi-arch `docker-buildx` push  
2. `make release-manifests` — writes `dist/install.yaml` (hardware profile)

## Step by step

```sh
# 1) Image
make release-image VERSION=v0.1.0
# override registry/org if needed:
# REGISTRY=quay.io/myorg make release-image VERSION=v0.1.0

# 2) Manifests pinned to that image
make release-manifests VERSION=v0.1.0

# 3) Record the digest for docs / NvidiaDpfAdapterImage
docker buildx imagetools inspect quay.io/opi/opi-nvidia-dpf-adapter:v0.1.0
```

## Outputs

| Path | Contents |
|------|----------|
| registry tag | `quay.io/opi/opi-nvidia-dpf-adapter:<VERSION>` |
| `dist/install.yaml` | Hardware deploy (manager + hardware VSP / NFD) |
| `dist/install-kind.yaml` | Kind/CI mock VSP |
| `dist/release-notes.env` | `IMG` / `VERSION` for notes or CI |

## dpu-operator consumption

After publish, point the operator at the image (prefer digest):

```yaml
# example field on DpuOperatorConfig / operator config
NvidiaDpfAdapterImage: quay.io/opi/opi-nvidia-dpf-adapter:v0.1.0
```

Standalone (without the operator deploying the adapter):

```sh
kubectl apply -f dist/install.yaml
```

## Scripts

| Script | Make target |
|--------|-------------|
| `scripts/release/publish-image.sh` | `make release-image` |
| `scripts/release/publish-manifests.sh` | `make release-manifests` |
| both | `make release` |

## CI (optional)

Pushing a tag `v*` runs [`.github/workflows/release.yml`](../.github/workflows/release.yml):

1. `docker login` to Docker Hub using secrets `DOCKERHUB_USERNAME` / `DOCKERHUB_TOKEN`
2. `make release-image` / `make release-manifests`
3. Uploads `dist/` as a workflow artifact

Repo Variables (optional): `DOCKERHUB_REGISTRY` (default `docker.io/opiproject`), `IMAGE_NAME` (default `opi-nvidia-dpf-adapter`).

```sh
git tag v0.1.0
git push origin v0.1.0
```

Contributor / hardware bring-up scripts stay under `scripts/platform`,
`scripts/bringup`, and `scripts/e2e` — they are not part of a public release.
