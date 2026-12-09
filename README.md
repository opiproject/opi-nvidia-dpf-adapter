# opi-nvidia-dpf-adapter

Companion operator that translates OPI cluster objects into NVIDIA DPF
objects. NVIDIA-specific code lives **here**, not in-tree in
[`opiproject/dpu-operator`](https://github.com/opiproject/dpu-operator).

Implementation contract:
[docs/hybrid-integration-design.md](docs/hybrid-integration-design.md).

```
OPI DataProcessingUnit   --FieldMapping YAML-->  DPUDevice + DPUFlavor + BFB + DPU
OPI ServiceFunctionChain --FieldMapping YAML-->  DPUService + DPUServiceInterface + DPUServiceChain
DpuOperatorConfig (vendor=nvidia) --> Lifecycle Manager EnsureInstalled
```

## Binaries

| Binary | Role |
|---|---|
| `cmd/main.go` | Cluster translator + LCM. Loads `config/mappings/*.yaml`, watches OPI GVKs, SSA-applies DPF GVKs. |
| `cmd/vsp` | Node plugin. Enumerates BlueField hardware, annotates `DataProcessingUnit`, serves the daemon unix-socket gRPC. |
## Hardware bring-up (BlueField)

**Run this:** [docs/user-guide-milestones.md](docs/user-guide-milestones.md)
(`hardware-bringup` → `verify-parity` → optional `verify-host-dpu-ping`).
`dpu-daemon` creates the host `DataProcessingUnit`; do not hand-apply
`dataprocessingunit-bf3-hardware.yaml` on that path.

Older M1–M3 write-ups are in `docs/hardware/` and are historical reference only.
Site-specific values: [docs/configuration.md](docs/configuration.md).

**Release (Quay):** see [docs/release.md](docs/release.md).

```sh
docker login quay.io
make release VERSION=v0.1.0
# → quay.io/opi/nvidia-dpf-adapter:v0.1.0 + dist/install.yaml
```

**What / why / roadmap (TSC):** [docs/adapter-overview.md](docs/adapter-overview.md).

Applying a `DpuOperatorConfig` with NVIDIA lifecycle annotations runs LCM
`EnsureInstalled`, which installs the pinned Helm chart when absent
(`SDKHelmClient` + Helm Go SDK). Prerequisites (cert-manager, Argo CD)
must already be present or LCM reports `Blocked`.

Pinned chart: `dpf-operator` **v26.4.0** from
`https://helm.ngc.nvidia.com/nvidia/doca` into namespace
`dpf-operator-system` (see `config/versions.yaml`).

## Quick start

Prerequisites: Go 1.26+, Docker, kubectl, a cluster with OPI CRDs.

```sh
go run ./cmd/main.go --mapping-dir=config/mappings --metrics-bind-address=0

kubectl apply -f config/samples/dpuoperatorconfig-nvidia.yaml
kubectl apply -f config/samples/dataprocessingunit.yaml
```

Deploy from an image:

```sh
make docker-build docker-push IMG=<registry>/opi-nvidia-dpf-adapter:<tag>
make deploy IMG=<registry>/opi-nvidia-dpf-adapter:<tag>
# Default DEPLOY_PROFILE=hardware (hardware VSP). Kind/CI: make deploy-kind IMG=...
```

## Tests

```sh
go test ./pkg/lifecycle/ ./pkg/mapping/ ./pkg/translation/ ./pkg/discovery/ ./pkg/vsp/ -count=1
make verify-api
make test-e2e   # Kind; needs Docker
```

## Docs

See [docs/README.md](docs/README.md).

## License

Copyright 2026 Kartikey Gupta.

Licensed under the Apache License, Version 2.0.
