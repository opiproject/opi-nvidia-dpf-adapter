# opi-nvidia-dpf-adapter

Companion operator that translates OPI cluster objects into NVIDIA DPF
objects. NVIDIA-specific code lives **here**, not in-tree in
[`opiproject/dpu-operator`](https://github.com/opiproject/dpu-operator).

## Who this repo is for

| | |
|---|---|
| **Developers / contributors** | You are in the right place. Build test images, run BlueField bring-up and parity, cut releases. Start at [docs/developer-workflow.md](docs/developer-workflow.md). |
| **End users of the DPU Operator** | Do **not** install from this tree. Follow [docs/install.md](docs/install.md): install [`dpu-operator`](https://github.com/opiproject/dpu-operator), set `NvidiaDpfAdapterImage`, apply `DpuOperatorConfig` with `vendor: nvidia`. |

Implementation contract:
[docs/hybrid-integration-design.md](docs/hybrid-integration-design.md).

```
OPI DataProcessingUnit   --FieldMapping YAML-->  DPUDevice + DPUFlavor + BFB + DPU
OPI ServiceFunctionChain --FieldMapping YAML-->  DPUService + DPUServiceInterface + DPUServiceChain
DpuOperatorConfig (vendor=nvidia) --> Lifecycle Manager EnsureInstalled
```

## Developer path (short)

Full detail: [docs/developer-workflow.md](docs/developer-workflow.md).

```text
platform-prepare
    → operator-build-push          # sibling dpu-operator tree
    → adapter-build-push           # THIS repo → your registry (test tag)
    → adapter-deploy
    → hardware-bringup
    → verify-parity
    → verify-host-dpu-ping         # optional
    → release                      # optional; public Quay
```

```sh
# Example: build and publish a test adapter image, then deploy it
REGISTRY=docker.io/<user> DEV_TAG=spi-sfc-e2e make adapter-build-deploy

# Hardware bring-up (after platform-prepare + operator images)
ALLOW_OS_INSTALL=1 REGISTRY=docker.io/<user> \
  DPU_OPERATOR_DIR=~/dpu-operator \
  IMG=docker.io/<user>/opi-nvidia-dpf-adapter:spi-sfc-e2e \
  make hardware-bringup

make verify-parity
```

`adapter-build-push` is for **developer / hardware testing**.  
`make release VERSION=vX.Y.Z` is for **public** multi-arch publish ([docs/release.md](docs/release.md)).

Site-specific values: [docs/configuration.md](docs/configuration.md).  
dh5 paste runbook: [docs/user-guide-milestones.md](docs/user-guide-milestones.md).

## Binaries

| Binary | Role |
|---|---|
| `cmd/main.go` | Cluster translator + LCM. Loads `config/mappings/*.yaml`, watches OPI GVKs, SSA-applies DPF GVKs. |
| `cmd/vsp` | Node plugin. Enumerates BlueField hardware, annotates `DataProcessingUnit`, serves the daemon unix-socket gRPC. |

Pinned chart: `dpf-operator` **v26.4.0** from
`https://helm.ngc.nvidia.com/nvidia/doca` into namespace
`dpf-operator-system` (see `config/versions.yaml`).

## Local / Kind quick checks

Prerequisites: Go 1.26+, Docker, kubectl.

```sh
go test ./pkg/lifecycle/ ./pkg/mapping/ ./pkg/translation/ ./pkg/discovery/ ./pkg/vsp/ -count=1
make verify-api
make test-e2e   # Kind; needs Docker
```

Kind mock deploy (not BlueField):

```sh
make docker-build IMG=opi-nvidia-dpf-adapter:dev
make deploy-kind IMG=opi-nvidia-dpf-adapter:dev
```

## Docs

See [docs/README.md](docs/README.md). Overview / roadmap:
[docs/adapter-overview.md](docs/adapter-overview.md).

## License

Copyright 2026.

Licensed under the Apache License, Version 2.0.
