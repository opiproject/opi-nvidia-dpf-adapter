# Developer workflow

**This repository is for developers and contributors** who build, test, and
publish the NVIDIA DPF adapter. It is **not** the end-user install path for
the OPI DPU Operator.

| Audience | What they use |
|----------|----------------|
| **End users** | [`opiproject/dpu-operator`](https://github.com/opiproject/dpu-operator): install the operator and set `NvidiaDpfAdapterImage` to a released adapter tag (e.g. from Quay). They do not clone or `make deploy` this tree. |
| **Developers** (this repo) | Change mappings / LCM / VSP, build a **test** image, prepare a BlueField cluster, run bring-up and parity, optionally cut a **release**. |

Long-form dh5 paste runbook: [user-guide-milestones.md](user-guide-milestones.md).  
Product vs site values (narrative): [configuration.md](configuration.md).  
Public Quay publish: [release.md](release.md).

## Ordered steps

```text
1. Prepare cluster     make platform-prepare
2. Build operator*     make operator-build-push   (sibling dpu-operator tree)
3. Build adapter       make adapter-build-push    ← test image (not release)
4. Deploy adapter      make adapter-deploy
5. Hardware bring-up   make hardware-bringup
6. Parity              make verify-parity
7. Host↔DPU ping       make verify-host-dpu-ping  (optional)
8. Release             make release VERSION=vX.Y.Z  (optional; public)
```

\* Steps 2–4 can also be driven inside `bringup-pre-create` when
`hardware-bringup` runs a cold create. Prefer the explicit adapter build
when iterating so you know which digest the cluster runs.

---

### 1. Prepare cluster

```sh
make platform-prepare
```

| Role | Path |
|------|------|
| Entry | `scripts/platform/prepare-cluster.sh` |
| Called by prepare | `scripts/platform/install-whereabouts.sh` |
| Called by prepare | `scripts/platform/fix-multus-k3s.sh` (only if Multus unhealthy or `FORCE_MULTUS_REINSTALL=1`) |
| Sample consumed | `config/samples/whereabouts/` |
| Sample consumed | `config/samples/vf-sf-ping/multus-k3s-helmchart.yaml` |

Also runs Helm installs inline (cert-manager, Argo CD, NFD) and creates `br-dpu`.

---

### 2. Build and push the dpu-operator

```sh
REGISTRY=docker.io/<user> DPU_OPERATOR_DIR=~/dpu-operator \
  make operator-build-push
```

| Role | Path |
|------|------|
| Entry | `scripts/bringup/build-push-dpu-operator.sh` |
| Runs in | sibling tree `$DPU_OPERATOR_DIR` via `task` / buildah (not a script in this repo) |

---

### 3. Build and push **this** adapter (test publish)

```sh
REGISTRY=docker.io/<user> DEV_TAG=spi-sfc-e2e make adapter-build-push
# or: make adapter-build-push IMG=docker.io/<user>/opi-nvidia-dpf-adapter:spi-sfc-e2e
```

| Role | Path |
|------|------|
| Entry | Makefile `adapter-build-push` → `docker-build` + `docker-push` |
| Build context | `Dockerfile` (manager + VSP + mappings) |
| Guard | Makefile `check-docker-context` (ensures `.dockerignore` keeps `config/mappings`) |

No shell script under `scripts/` for this step — Make only.  
**Not** `make release` / `scripts/release/*`.

---

### 4. Deploy the adapter

```sh
REGISTRY=docker.io/<user> DEV_TAG=spi-sfc-e2e make adapter-deploy
```

| Role | Path |
|------|------|
| Entry | Makefile `adapter-deploy` → `deploy` |
| Also | Makefile `install-dpf-crds` → kustomize `test/e2e/crds/dpf` |
| Kustomize root (default) | `config/overlays/hardware/` |
| Hardware patches | `config/overlays/hardware/manager-pull-always-patch.yaml`, `pci-patch.yaml`, NFD rules, `delete-vsp-daemonset.yaml` |
| Kind / CI instead | `make deploy-kind` → `config/default` |

One-shot: `make adapter-build-deploy` (= steps 3 + 4).

---

### 5. Hardware bring-up

```sh
ALLOW_OS_INSTALL=1 REGISTRY=docker.io/<user> \
  DPU_OPERATOR_DIR=~/dpu-operator \
  IMG=docker.io/<user>/opi-nvidia-dpf-adapter:spi-sfc-e2e \
  make hardware-bringup
```

| Role | Path |
|------|------|
| Entry | `scripts/bringup/hardware-bringup.sh` |
| Cold create only | `scripts/bringup/bringup-pre-create.sh` |
| From pre-create | `scripts/bringup/deploy-dpu-operator.sh` |
| From pre-create | Makefile `docker-build` / `docker-push` / `deploy` (if Hub missing `IMG` or `FORCE_ADAPTER_REBUILD=1`) |
| From pre-create | `scripts/platform/fix-argo-app-namespaces.sh` |
| From pre-create | `scripts/platform/fix-multus-k3s.sh` |
| After pre-create | `scripts/platform/patch-dpu-daemon.sh` |
| Flavor apply | `config/samples/dpuflavor-bf3-hardware.yaml` |
| Break-glass (optional) | `scripts/bringup/strip-bf-kubelet-config.sh` via `make strip-bf-kubelet-config` |

On a second run with DPU already Ready, only the wait / tenant checks run (no reflash).

---

### 6. Parity

```sh
make verify-parity
```

| Role | Path |
|------|------|
| Entry / runner | `scripts/e2e/verify-parity.sh` |
| Shared helpers | `scripts/e2e/lib/verify-common.sh` (sourced) |
| Host fixes | `scripts/platform/install-whereabouts.sh` |
| Host fixes | `scripts/platform/patch-dpu-daemon.sh` |
| Phase A | `scripts/e2e/verify-detection.sh` |
| Phase B | `scripts/e2e/verify-vf-attach.sh` |
| Phase C | `scripts/e2e/verify-sfc-chain.sh` |

Phase C expects the parity chart already published (`make sample-push-parity-fw-chart` → `scripts/samples/push-parity-fw-chart.sh`).

---

### 7. Host↔DPU ping (optional)

```sh
REGISTRY=docker.io/<user> make sample-push-ping-sf-chart   # once
make verify-host-dpu-ping
```

| Role | Path |
|------|------|
| Chart push (once) | `scripts/samples/push-ping-sf-chart.sh` |
| Chart source | `config/samples/vf-sf-ping/charts/ping-sf/` |
| Entry | `scripts/e2e/verify-host-dpu-ping.sh` |
| Samples applied | `config/samples/vf-sf-ping/00-*.yaml` … `08-*.yaml` |

---

### 8. Release (optional — public)

```sh
docker login quay.io
make release VERSION=v0.1.0
```

| Role | Path |
|------|------|
| Entry | Makefile `release` → `release-image` + `release-manifests` |
| Image | `scripts/release/publish-image.sh` → `make docker-buildx` |
| Manifests | `scripts/release/publish-manifests.sh` |
| Outputs | registry tag + `dist/install.yaml`, `dist/install-kind.yaml`, `dist/release-notes.env` |
| CI (tag `v*`) | `.github/workflows/release.yml` |

Details: [release.md](release.md).

---

## Script map (all eight)

| # | Make target | Primary script(s) |
|---|-------------|-------------------|
| 1 | `platform-prepare` | `scripts/platform/prepare-cluster.sh` (+ `install-whereabouts.sh`, `fix-multus-k3s.sh`) |
| 2 | `operator-build-push` | `scripts/bringup/build-push-dpu-operator.sh` |
| 3 | `adapter-build-push` | Makefile `docker-build` / `docker-push` (no `scripts/` file) |
| 4 | `adapter-deploy` | Makefile `deploy` + `config/overlays/hardware/` |
| 5 | `hardware-bringup` | `scripts/bringup/hardware-bringup.sh` → `bringup-pre-create.sh`, `deploy-dpu-operator.sh`, `patch-dpu-daemon.sh`, … |
| 6 | `verify-parity` | `scripts/e2e/verify-parity.sh` → `verify-{detection,vf-attach,sfc-chain}.sh` + `lib/verify-common.sh` |
| 7 | `verify-host-dpu-ping` | `scripts/e2e/verify-host-dpu-ping.sh` (+ once: `scripts/samples/push-ping-sf-chart.sh`) |
| 8 | `release` | `scripts/release/publish-image.sh`, `scripts/release/publish-manifests.sh` |

---

## Configurable parameters (site / lab-specific)

Change these for another host, registry, or OOB network. dh5 values are what
this tree was proven with. Product constants (vendor=`nvidia`, PCI IDs, etc.)
stay in [configuration.md](configuration.md) under **Generic**.

### Images and registry

| Parameter | dh5 / default | Used by | Notes |
|-----------|---------------|---------|--------|
| `REGISTRY` | `docker.io/sknrao` | 2, 3, 5, 7, 8 | Your push registry; release default is `quay.io/opi` |
| `IMG` | `docker.io/sknrao/opi-nvidia-dpf-adapter:spi-sfc-e2e` | 3, 4, 5 | Full adapter image; overrides `DEV_*` when set |
| `DEV_TAG` | `dev` | 3, 4 | Tag for `DEV_IMG` |
| `DEV_IMAGE_NAME` | `opi-nvidia-dpf-adapter` | 3, 4 | Same repository as `IMAGE_NAME`; test tag is `DEV_TAG` |
| `DEV_IMG` | `$(REGISTRY)/$(DEV_IMAGE_NAME):$(DEV_TAG)` | 3, 4 | Computed test image |
| `IMAGE_NAME` | `opi-nvidia-dpf-adapter` | 8 | Release repository name |
| `VERSION` | git tag / `latest` | 8 | Public release tag |
| `RELEASE_IMG` | `$(REGISTRY)/$(IMAGE_NAME):$(VERSION)` | 8 | Computed release image |
| `PLATFORMS` | `linux/amd64,linux/arm64` | 8 | `docker-buildx` arches |
| `DPU_OPERATOR_DIR` | `$HOME/dpu-operator` | 2, 5 | Sibling operator checkout |
| `DPU_OPERATOR_TMP` | `/tmp/dpu-operator-tmp` | 2 | Go/buildah cache parent |
| `FORCE_ADAPTER_REBUILD` | `0` | 5 (pre-create) | `1` = always rebuild adapter even if Hub has tag |

### Cluster / DPF / OOB

| Parameter | dh5 / default | Used by | Notes |
|-----------|---------------|---------|--------|
| `DPUCLUSTER_VIP` | `172.22.1.200` | 5 | Must be free on OOB L2; also hardcoded in hardware overlay `--dpu-cluster-vip` |
| `DPUCLUSTER_BRIDGE` | `br-dpu` | 5 | Host bridge; also overlay `--dpu-cluster-bridge` |
| Overlay VIP/bridge/flavor | see `config/overlays/hardware/manager-pull-always-patch.yaml` | 4, 5 | Edit YAML to change LCM flags for all deploys |
| `dpf.bfbURL` | Ubuntu 24.04 BF bundle on `content.mellanox.com` | 4, 5 | `config/versions.yaml`; override with `--vsp-bfb-url` |
| Flavor object | `dpf-lab-ovs-flavor` | 5 | `config/samples/dpuflavor-bf3-hardware.yaml` + overlay `--vsp-flavor` / `--dpu-gate-flavor` |
| Gate cluster | `dpu-cluster-1` / `dpf-operator-system` | 4 | Overlay `--dpu-gate-cluster` / `--dpu-gate-namespace` |
| `ALLOW_OS_INSTALL` | `0` | 5 | `1` required to create/flash a DPU (reboots host) |
| `CREATE_TIMEOUT_SEC` | `3600` | 5 | Wait for DPU Ready |
| `DPU_HOST` / `DPU_USER` / `DPU_PASS` | unset | 5 | Break-glass SSH strip on BF |
| `TENANT_KUBECONFIG` | `/tmp/dpu-cluster.kubeconfig` | 5, 6, 7 | Written from DPF secret |
| `DPF_NS` | `dpf-operator-system` | 5–7 | |
| `DPU_OPERATOR_NS` | `openshift-dpu-operator` | patch / teardown | |
| `ADAPTER_NS` | `opi-nvidia-dpf-adapter-system` | teardown | |
| `DEPLOY_PROFILE` | `hardware` | 4 | `kind` for mock VSP |
| `KUBECTL` / `HELM` | `kubectl` / `helm` | most | |

### Platform / k3s

| Parameter | dh5 / default | Used by | Notes |
|-----------|---------------|---------|--------|
| `FORCE_MULTUS_REINSTALL` | `0` | 1 | `1` forces Multus recipe |
| `RESTART_K3S` | `0` | Multus script | |
| `SKIP_IF_HEALTHY` | `1` | Multus script | |
| `WHEREABOUTS_VERSION` | `v0.9.4` | 1, 6 | |
| `WHEREABOUTS_BIN` | unset | 1, 6 | Offline path to binary |
| `OPT_CNI` / `OPT_CNI_BIN` | `/opt/cni` / `/opt/cni/bin` | 1, 6, 7 | |
| `K3S_CNI` / `K3S_CNI_BIN` | under `/var/lib/rancher/k3s/data/cni` | 1, 6, 7 | |
| Argo `application.namespaces` | `argocd,dpf-operator-system` | 1 | Set in `prepare-cluster.sh` Helm args |

### Parity / ping / charts

| Parameter | dh5 / default | Used by | Notes |
|-----------|---------------|---------|--------|
| `SKIP_HOST_FIXES` | `0` | 6 | Skip whereabouts + daemon patch in runner |
| `SFC_NAD` | `dpf-operator-system/mybrsfc` (often override `…/mybrsfc-lab`) | 6 | Tenant NAD for C7 |
| `SFC_NS` | `dpf-operator-system` | 6 (C7) | Namespace for OPI SFC |
| `CHART_REPO` | `oci://registry-1.docker.io/sknrao` | 6 | Parity-fw chart repo |
| `CHART_NAME` | `parity-fw` | 6 | |
| `CHART_VERSION` | `0.1.0` | 6, chart push | |
| `PING_IMAGE` | `registry.k8s.io/e2e-test-images/agnhost:2.45` | 6 | |
| `EXTERNAL_IP` | `1.1.1.1` | 6 | External ping target in attach tests |
| `HOST_IP` / `DPU_IP` | `10.10.10.2` / `10.10.10.1` | 7 | Ping path addresses |
| Ping chart `repoURL` | in `config/samples/vf-sf-ping/07-ping-sf-dpuservice.yaml` | 7 | Must match where you pushed |

### Teardown (related)

| Parameter | Default | Script |
|-----------|---------|--------|
| — | — | `scripts/bringup/teardown-full.sh` via `make teardown` |

---

## Teardown

```sh
make teardown
```

Entry: `scripts/bringup/teardown-full.sh`.  
Keeps cert-manager, Argo, NFD, Multus. Details: [user-guide-teardown.md](user-guide-teardown.md).
