# Image URL to use all building/pushing image targets (local/dev default).
IMG ?= controller:latest

# Registry used for developer (test) images and for public release.
# Developers usually override: REGISTRY=docker.io/<user>
REGISTRY ?= quay.io/opi
IMAGE_NAME ?= nvidia-dpf-adapter

# Developer / hardware-test image (not a public release). Build+push before bring-up.
# DEV_IMAGE_NAME defaults to the repo-style name used on personal registries.
DEV_TAG ?= dev
DEV_IMAGE_NAME ?= opi-nvidia-dpf-adapter
DEV_IMG ?= $(REGISTRY)/$(DEV_IMAGE_NAME):$(DEV_TAG)

# Public release coordinates (make release / release-image / release-manifests).
VERSION ?= $(shell git describe --tags --exact-match 2>/dev/null || git describe --tags --always --dirty 2>/dev/null || echo latest)
RELEASE_IMG ?= $(REGISTRY)/$(IMAGE_NAME):$(VERSION)
# release-* uses RELEASE_IMG unless the caller set IMG to a non-default value.
RELEASE_PUSH_IMG = $(if $(filter controller:latest,$(IMG)),$(RELEASE_IMG),$(IMG))
PLATFORMS ?= linux/amd64,linux/arm64

# DEPLOY_PROFILE selects the kustomize root for deploy/undeploy.
#   hardware (default) — manager renders the hardware VSP; NFD BlueField label rule
#   kind               — mock VSP for kind/CI (config/default)
DEPLOY_PROFILE ?= hardware
ifeq ($(DEPLOY_PROFILE),kind)
DEPLOY_KUSTOMIZE_DIR ?= config/default
else ifeq ($(DEPLOY_PROFILE),hardware)
DEPLOY_KUSTOMIZE_DIR ?= config/overlays/hardware
else
$(error Unknown DEPLOY_PROFILE=$(DEPLOY_PROFILE); use hardware or kind)
endif
# YEAR defines the year value used for substituting the YEAR placeholder in the boilerplate header.
YEAR ?= $(shell date +%Y)

# Get the currently used golang install path (in GOPATH/bin, unless GOBIN is set)
ifeq (,$(shell go env GOBIN))
GOBIN=$(shell go env GOPATH)/bin
else
GOBIN=$(shell go env GOBIN)
endif

# CONTAINER_TOOL defines the container tool to be used for building images.
# Be aware that the target commands are only tested with Docker which is
# scaffolded by default. However, you might want to replace it to use other
# tools. (i.e. podman)
CONTAINER_TOOL ?= docker

# Setting SHELL to bash allows bash commands to be executed by recipes.
# Options are set to exit when a recipe line exits non-zero or a piped command fails.
SHELL = /usr/bin/env bash -o pipefail
.SHELLFLAGS = -ec

.PHONY: all
all: build

##@ General

# The help target prints out all targets with their descriptions organized
# beneath their categories. The categories are represented by '##@' and the
# target descriptions by '##'. The awk command is responsible for reading the
# entire set of makefiles included in this invocation, looking for lines of the
# file as xyz: ## something, and then pretty-format the target and help. Then,
# if there's a line with ##@ something, that gets pretty-printed as a category.
# More info on the usage of ANSI control characters for terminal formatting:
# https://en.wikipedia.org/wiki/ANSI_escape_code#SGR_parameters
# More info on the awk command:
# http://linuxcommand.org/lc3_adv_awk.php

.PHONY: help
help: ## Display this help.
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_0-9-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

##@ Development

.PHONY: generate-rbac
generate-rbac: ## Generate the translation controller's RBAC markers from config/mappings.
	go run ./tools/gen-rbac

.PHONY: verify-rbac
verify-rbac: ## Fail if the generated RBAC markers are stale.
	go run ./tools/gen-rbac -check

# Exclude ./third_party/... — nested go.mod stubs break controller-gen
# (missing go.sum / "lstat ... no such file" when paths are mis-quoted).
# Pass each package root as its own paths= flag (controller-gen []string).
CONTROLLER_GEN_PATH_FLAGS ?= paths=./cmd/... paths=./pkg/... paths=./test/...

.PHONY: verify-manifests
verify-manifests: generate-rbac controller-gen ## Fail if config/rbac/role.yaml is stale.
	tmpdir="$$(mktemp -d)" ; \
	"$(CONTROLLER_GEN)" rbac:roleName=manager-role $(CONTROLLER_GEN_PATH_FLAGS) output:rbac:dir="$$tmpdir" ; \
	diff -u config/rbac/role.yaml "$$tmpdir/role.yaml" ; \
	rm -rf "$$tmpdir"

.PHONY: verify-api
verify-api: ## Fail if mappings write fields the pinned CRDs do not have, or a BlueField source does not emit a schema-valid DPU set.
	go test ./pkg/mapping/ ./pkg/lifecycle/ -count=1 -run 'TestMappingFieldsExistInVendoredCRDs|TestNVIDIASourceEmitsSchemaValidDPFResources|TestNonBlueFieldSourceEmitsNoDPFResources|TestSFCFixturesMatchPinnedHelmChartPatch|TestPinnedVersionsAgree|TestPinnedNVIDIAWindowMatchesVersionsYAML'

.PHONY: manifests
manifests: generate-rbac controller-gen ## Generate WebhookConfiguration, ClusterRole and CustomResourceDefinition objects.
	"$(CONTROLLER_GEN)" rbac:roleName=manager-role crd webhook $(CONTROLLER_GEN_PATH_FLAGS) \
		output:crd:artifacts:config=config/crd/bases \
		output:rbac:dir=config/rbac

.PHONY: generate
generate: controller-gen ## Generate code containing DeepCopy, DeepCopyInto, and DeepCopyObject method implementations.
	"$(CONTROLLER_GEN)" object:headerFile="tools/boilerplate.go.txt",year=$(YEAR) $(CONTROLLER_GEN_PATH_FLAGS)

.PHONY: fmt
fmt: ## Run go fmt against code.
	go fmt ./...

.PHONY: vet
vet: ## Run go vet against code.
	go vet ./...

.PHONY: test
test: manifests generate fmt vet setup-envtest ## Run tests.
	KUBEBUILDER_ASSETS="$(shell "$(ENVTEST)" use $(ENVTEST_K8S_VERSION) --bin-dir "$(LOCALBIN)" -p path)" go test $$(go list ./... | grep -v /e2e) -coverprofile cover.out

# Kind e2e: builds the image (manager + /vsp), loads it, installs vendored
# OPI/DPF CRDs, deploys the translator and mock VSP, then asserts DPUDevice
# and DPUService objects appear. Override the cluster name with KIND_CLUSTER.
# kubectl kuberc is disabled by default for test isolation; enable with:
# - KUBECTL_KUBERC=true
# CertManager is installed by default; skip with:
# - CERT_MANAGER_INSTALL_SKIP=true
KIND_CLUSTER ?= opi-nvidia-dpf-adapter-test-e2e

.PHONY: docker-preflight
docker-preflight: ## Fail fast when the Docker daemon is not reachable (Kind e2e).
	@command -v docker >/dev/null 2>&1 || { \
		echo "docker is not installed."; \
		exit 1; \
	}
	@docker info >/dev/null 2>&1 || { \
		echo "Docker daemon is not reachable at the current DOCKER_HOST/socket."; \
		echo "Start Docker Desktop (or set DOCKER_HOST) before Kind e2e."; \
		exit 1; \
	}

.PHONY: setup-test-e2e
setup-test-e2e: docker-preflight ## Set up a Kind cluster for e2e tests if it does not exist
	@command -v $(KIND) >/dev/null 2>&1 || { \
		echo "Kind is not installed. Please install Kind manually."; \
		exit 1; \
	}
	@case "$$($(KIND) get clusters)" in \
		*"$(KIND_CLUSTER)"*) \
			echo "Kind cluster '$(KIND_CLUSTER)' already exists. Skipping creation." ;; \
		*) \
			echo "Creating Kind cluster '$(KIND_CLUSTER)'..."; \
			$(KIND) create cluster --name $(KIND_CLUSTER) ;; \
	esac

.PHONY: test-e2e
test-e2e: setup-test-e2e manifests generate fmt vet ## Run the e2e tests. Expected an isolated environment using Kind.
	KIND=$(KIND) KIND_CLUSTER=$(KIND_CLUSTER) go test -tags=e2e ./test/e2e/ -v -ginkgo.v
	$(MAKE) cleanup-test-e2e

.PHONY: cleanup-test-e2e
cleanup-test-e2e: ## Tear down the Kind cluster used for e2e tests
	@$(KIND) delete cluster --name $(KIND_CLUSTER)

.PHONY: check-no-private-data
check-no-private-data: ## Fail if private access details or real serials are tracked.
	bash ./scripts/check-no-private-data.sh

.PHONY: lint
lint: check-no-private-data verify-rbac verify-api verify-manifests golangci-lint ## Run golangci-lint linter
	"$(GOLANGCI_LINT)" run

.PHONY: lint-fix
lint-fix: golangci-lint ## Run golangci-lint linter and perform fixes
	"$(GOLANGCI_LINT)" run --fix

.PHONY: lint-config
lint-config: golangci-lint ## Verify golangci-lint linter configuration
	"$(GOLANGCI_LINT)" config verify

##@ Build

.PHONY: build
build: manifests generate fmt vet ## Build manager and VSP binaries.
	go build -o bin/manager cmd/main.go
	go build -o bin/vsp cmd/vsp/main.go

.PHONY: run
run: manifests generate fmt vet ## Run a controller from your host.
	go run ./cmd/main.go

# If you wish to build the manager image targeting other platforms you can use the --platform flag.
# (i.e. docker build --platform linux/arm64). However, you must enable docker buildKit for it.
# More info: https://docs.docker.com/develop/develop-images/build_enhancements/
.PHONY: check-docker-context
check-docker-context: ## Fail fast if .dockerignore drops FieldMappings (image COPY /mappings).
	@test -f config/mappings/dataprocessingunit.yaml
	@test -f config/mappings/servicefunctionchain.yaml
	@grep -E '^!config/mappings/\*\*$$|^!config/mappings/\*$$' .dockerignore >/dev/null \
		|| { echo "ERROR: .dockerignore must contain '!config/mappings/**' (Dockerfile COPY /mappings)"; exit 1; }

.PHONY: docker-build
docker-build: check-docker-context ## Build docker image with the manager, VSP, and OPI daemon binaries.
	$(CONTAINER_TOOL) build -t ${IMG} .

.PHONY: docker-push
docker-push: ## Push docker image with the manager.
	$(CONTAINER_TOOL) push ${IMG}

# PLATFORMS is set with the release defaults above (linux/amd64,linux/arm64).
# Override for extra arches when needed (e.g. PLATFORMS=linux/amd64,linux/arm64,linux/s390x).
.PHONY: docker-buildx
docker-buildx: ## Build and push docker image for the manager for cross-platform support
	# copy existing Dockerfile and insert --platform=${BUILDPLATFORM} into Dockerfile.cross, and preserve the original Dockerfile
	sed -e '1 s/\(^FROM\)/FROM --platform=\$$\{BUILDPLATFORM\}/; t' -e ' 1,// s//FROM --platform=\$$\{BUILDPLATFORM\}/' Dockerfile > Dockerfile.cross
	- $(CONTAINER_TOOL) buildx create --name opi-nvidia-dpf-adapter-builder
	$(CONTAINER_TOOL) buildx use opi-nvidia-dpf-adapter-builder
	- $(CONTAINER_TOOL) buildx build --push --platform=$(PLATFORMS) --tag ${IMG} -f Dockerfile.cross .
	- $(CONTAINER_TOOL) buildx rm opi-nvidia-dpf-adapter-builder
	rm Dockerfile.cross

.PHONY: build-installer
build-installer: manifests generate kustomize ## Generate a consolidated YAML with CRDs and deployment.
	mkdir -p dist
	cd config/manager && "$(KUSTOMIZE)" edit set image controller=${IMG}
	cd config/vsp && "$(KUSTOMIZE)" edit set image controller=${IMG}
	"$(KUSTOMIZE)" build config/default > dist/install.yaml

##@ Deployment

ifndef ignore-not-found
  ignore-not-found = false
endif

.PHONY: install
install: manifests kustomize ## Install CRDs into the K8s cluster specified in ~/.kube/config.
	@out="$$( "$(KUSTOMIZE)" build config/crd 2>/dev/null || true )"; \
	if [ -n "$$out" ]; then echo "$$out" | "$(KUBECTL)" apply -f -; else echo "No CRDs to install; skipping."; fi

.PHONY: uninstall
uninstall: manifests kustomize ## Uninstall CRDs from the K8s cluster specified in ~/.kube/config. Call with ignore-not-found=true to ignore resource not found errors during deletion.
	@out="$$( "$(KUSTOMIZE)" build config/crd 2>/dev/null || true )"; \
	if [ -n "$$out" ]; then echo "$$out" | "$(KUBECTL)" delete --ignore-not-found=$(ignore-not-found) -f -; else echo "No CRDs to delete; skipping."; fi

# Vendored NVIDIA DPF API surface (test/e2e/crds/dpf). Required on a fresh
# cluster before the manager can watch DPU — do not kubectl apply -f that
# directory (it tries to apply kustomization.yaml as a cluster object).
# Kustomization stamps Helm ownership so LCM install can adopt the seed.
.PHONY: install-dpf-crds
install-dpf-crds: kustomize ## Install vendored NVIDIA DPF CRD fixtures (hardware seed).
	"$(KUSTOMIZE)" build test/e2e/crds/dpf | "$(KUBECTL)" apply --server-side --force-conflicts -f -

.PHONY: deploy
deploy: manifests kustomize install-dpf-crds ## Deploy controller (DEPLOY_PROFILE=hardware hardware VSP default; kind for mock).
	cd config/manager && "$(KUSTOMIZE)" edit set image controller=${IMG}
	cd config/vsp && "$(KUSTOMIZE)" edit set image controller=${IMG}
	"$(KUSTOMIZE)" build $(DEPLOY_KUSTOMIZE_DIR) | "$(KUBECTL)" apply -f -

.PHONY: deploy-kind
deploy-kind: ## Deploy mock VSP profile for kind/CI.
	$(MAKE) deploy DEPLOY_PROFILE=kind IMG=$(IMG)

.PHONY: undeploy
undeploy: kustomize ## Undeploy controller (same DEPLOY_PROFILE as deploy).
	"$(KUSTOMIZE)" build $(DEPLOY_KUSTOMIZE_DIR) | "$(KUBECTL)" delete --ignore-not-found=$(ignore-not-found) -f -

# Contributor scripts: always `bash ./scripts/...` (never chmod +x) so git mode stays clean.

##@ Platform

.PHONY: platform-k3s-join-surface
platform-k3s-join-surface: ## One-shot: kubeadm-join surface on k3s (cluster-info, token, RBAC, optional Argo).
	bash ./scripts/platform/k3s-kubeadm-join-surface.sh

.PHONY: platform-kamaji
platform-kamaji: ## Install Kamaji (DPF 26.4 prereq) for Kamaji-backed DPUCluster.
	bash ./scripts/platform/install-kamaji.sh

.PHONY: platform-fix-argo-namespaces
platform-fix-argo-namespaces: ## Set Argo application.namespaces=argocd,dpf-operator-system (no brackets).
	bash ./scripts/platform/fix-argo-app-namespaces.sh

.PHONY: platform-verify-prereqs
platform-verify-prereqs: ## Read-only: Multus + Argo namespaces + OVS flavor.
	bash ./scripts/platform/verify-operational-prereqs.sh

.PHONY: platform-install-whereabouts
platform-install-whereabouts: ## Root on host: whereabouts binary + CRDs/DS for default-sriov-net.
	bash ./scripts/platform/install-whereabouts.sh

.PHONY: platform-patch-dpu-daemon
platform-patch-dpu-daemon: ## Patch dpu-daemon runAsUser=0 + CNI hostPaths for whereabouts IPAM.
	bash ./scripts/platform/patch-dpu-daemon.sh

.PHONY: platform-prepare
platform-prepare: ## Root on host: cert-manager, Argo, NFD, br-dpu, Multus, whereabouts. Not DPF or the DPU.
	bash ./scripts/platform/prepare-cluster.sh

.PHONY: platform-fix-multus
platform-fix-multus: ## Multus on k3s via rke2-multus HelmChart (see docs/hardware/multus-k3s.md).
	bash ./scripts/platform/fix-multus-k3s.sh

##@ Adapter (developer)

# Build and publish a test image to your registry, then deploy it to the cluster.
# This is NOT make release (Quay / versioned public publish). Docs: docs/developer-workflow.md
.PHONY: adapter-build-push
adapter-build-push: ## Build+push adapter test image (REGISTRY + DEV_TAG, or IMG=...).
	@img="$(if $(filter controller:latest,$(IMG)),$(DEV_IMG),$(IMG))"; \
	echo "Building and pushing $${img}"; \
	$(MAKE) docker-build docker-push IMG="$${img}"

.PHONY: adapter-deploy
adapter-deploy: ## Deploy adapter from IMG (default DEV_IMG). Hardware VSP profile.
	@img="$(if $(filter controller:latest,$(IMG)),$(DEV_IMG),$(IMG))"; \
	echo "Deploying $${img}"; \
	$(MAKE) deploy IMG="$${img}"

.PHONY: adapter-build-deploy
adapter-build-deploy: adapter-build-push adapter-deploy ## Build+push test image, then deploy (before hardware-bringup).

##@ Bring-up

.PHONY: hardware-bringup
hardware-bringup: ## One-shot: DPF + Kamaji + DPU cluster Ready. Reflash only with ALLOW_OS_INSTALL=1.
	bash ./scripts/bringup/hardware-bringup.sh

.PHONY: bringup-pre-create
bringup-pre-create: ## Clean→DPUCluster (stops before the flavor, which opens the dpu=true gate).
	bash ./scripts/bringup/bringup-pre-create.sh

.PHONY: teardown
teardown: ## Levels A–E full reset (stops before Create; keeps cert-manager/Argo/NFD/Multus).
	bash ./scripts/bringup/teardown-full.sh

.PHONY: strip-bf-kubelet-config
strip-bf-kubelet-config: ## Strip Kamaji 1.35 kubelet fields on BF (needs DPU_HOST).
	bash ./scripts/bringup/strip-bf-kubelet-config.sh

.PHONY: operator-build-push
operator-build-push: ## amd64 build+push OPI dpu-operator images (needs REGISTRY, DPU_OPERATOR_DIR).
	bash ./scripts/bringup/build-push-dpu-operator.sh

.PHONY: operator-deploy
operator-deploy: ## Deploy OPI dpu-operator (CRD race + webhook + Ready gate; needs REGISTRY, DPU_OPERATOR_DIR).
	bash ./scripts/bringup/deploy-dpu-operator.sh

##@ E2E verify

.PHONY: verify-detection
verify-detection: ## Phase A (A10): VP, dpu=true, host DPU Ready/DPFReady. Does not create a DPU.
	bash ./scripts/e2e/verify-detection.sh

.PHONY: verify-vf-attach
verify-vf-attach: ## Phase B (B8): pods on openshift.io/dpu, VF, ping, delete. Does not reflash.
	bash ./scripts/e2e/verify-vf-attach.sh

.PHONY: verify-sfc-chain
verify-sfc-chain: ## Phase C (C7): chart SFC emit + delete restores default chain. Does not reflash.
	bash ./scripts/e2e/verify-sfc-chain.sh

.PHONY: verify-parity
verify-parity: ## Host fixes + detection + vf-attach + sfc-chain. Does not reflash.
	bash ./scripts/e2e/verify-parity.sh

.PHONY: verify-host-dpu-ping
verify-host-dpu-ping: ## Host pod and DPU-cluster pod ping each other. Requires hardware-bringup.
	bash ./scripts/e2e/verify-host-dpu-ping.sh

.PHONY: verify-sfc-legacy
verify-sfc-legacy: ## LEGACY: apply SFC sample; wait for DPUService graph + DPFReady.
	bash ./scripts/e2e/verify-sfc-legacy.sh

.PHONY: verify-vf-sf-ping-legacy
verify-vf-sf-ping-legacy: ## LEGACY (refuses unless ALLOW_LEGACY=1). Use verify-host-dpu-ping.
	bash ./scripts/e2e/verify-vf-sf-ping-legacy.sh

##@ Samples

.PHONY: sample-push-ping-sf-chart
sample-push-ping-sf-chart: ## Helm package+push ping-sf chart (needs REGISTRY=docker.io/<user> or quay.io/<org>).
	bash ./scripts/samples/push-ping-sf-chart.sh

.PHONY: sample-push-parity-fw-chart
sample-push-parity-fw-chart: ## Helm package+push parity-fw chart for C7 (needs REGISTRY).
	bash ./scripts/samples/push-parity-fw-chart.sh

##@ Debug

.PHONY: debug-collect-cluster-state
debug-collect-cluster-state: ## Dump host k3s + DPU tenant inventory (docs/hardware/cluster-state.md).
	bash ./scripts/debug/collect-cluster-state.sh

.PHONY: debug-spike-dataplane
debug-spike-dataplane: ## S1-S6 data-plane spike evidence (ACTIVE=1 adds temporary VF/chain tests).
	ACTIVE=$(ACTIVE) bash ./scripts/debug/spike-nvidia-dataplane.sh

##@ Release

.PHONY: release-image
release-image: ## Multi-arch build+push to REGISTRY (default quay.io/opi/nvidia-dpf-adapter:VERSION).
	REGISTRY=$(REGISTRY) IMAGE_NAME=$(IMAGE_NAME) VERSION=$(VERSION) IMG=$(RELEASE_PUSH_IMG) PLATFORMS=$(PLATFORMS) \
		bash ./scripts/release/publish-image.sh

.PHONY: release-manifests
release-manifests: ## Write dist/install.yaml (hardware) + install-kind.yaml pinned to RELEASE_IMG.
	REGISTRY=$(REGISTRY) IMAGE_NAME=$(IMAGE_NAME) VERSION=$(VERSION) IMG=$(RELEASE_PUSH_IMG) \
		bash ./scripts/release/publish-manifests.sh

.PHONY: release
release: release-image release-manifests ## Publish image and generate dist/ install YAML. Docs: docs/release.md.
	@echo "OK release $(RELEASE_PUSH_IMG)"
	@echo "See docs/release.md"

##@ Dependencies

## Location to install dependencies to
LOCALBIN ?= $(shell pwd)/bin
$(LOCALBIN):
	mkdir -p "$(LOCALBIN)"

## Tool Binaries
KUBECTL ?= kubectl
KIND ?= kind
KUSTOMIZE ?= $(LOCALBIN)/kustomize
CONTROLLER_GEN ?= $(LOCALBIN)/controller-gen
ENVTEST ?= $(LOCALBIN)/setup-envtest
GOLANGCI_LINT = $(LOCALBIN)/golangci-lint

## Tool Versions
KUSTOMIZE_VERSION ?= v5.8.1
CONTROLLER_TOOLS_VERSION ?= v0.21.0

#ENVTEST_VERSION is the controller-runtime version to use for setup-envtest, derived from go.mod
ENVTEST_VERSION ?= $(shell v='$(call gomodver,sigs.k8s.io/controller-runtime)'; \
  [ -n "$$v" ] || { echo "Set ENVTEST_VERSION manually (controller-runtime replace has no tag)" >&2; exit 1; }; \
  printf '%s\n' "$$v")

#ENVTEST_K8S_VERSION is the version of Kubernetes to use for setting up ENVTEST binaries (i.e. 1.31)
ENVTEST_K8S_VERSION ?= $(shell v='$(call gomodver,k8s.io/api)'; \
  [ -n "$$v" ] || { echo "Set ENVTEST_K8S_VERSION manually (k8s.io/api replace has no tag)" >&2; exit 1; }; \
  printf '%s\n' "$$v" | sed -E 's/^v?[0-9]+\.([0-9]+).*/1.\1/')

GOLANGCI_LINT_VERSION ?= v2.12.2
GOVULNCHECK_VERSION ?= v1.1.4

.PHONY: govulncheck
govulncheck: $(LOCALBIN) ## Scan the module graph for known Go vulnerabilities.
	GOBIN="$(LOCALBIN)" go install golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION)
	"$(LOCALBIN)/govulncheck" ./...

.PHONY: kustomize
kustomize: $(KUSTOMIZE) ## Download kustomize locally if necessary.
$(KUSTOMIZE): $(LOCALBIN)
	$(call go-install-tool,$(KUSTOMIZE),sigs.k8s.io/kustomize/kustomize/v5,$(KUSTOMIZE_VERSION))

.PHONY: controller-gen
controller-gen: $(CONTROLLER_GEN) ## Download controller-gen locally if necessary.
$(CONTROLLER_GEN): $(LOCALBIN)
	$(call go-install-tool,$(CONTROLLER_GEN),sigs.k8s.io/controller-tools/cmd/controller-gen,$(CONTROLLER_TOOLS_VERSION))

.PHONY: setup-envtest
setup-envtest: envtest ## Download the binaries required for ENVTEST in the local bin directory.
	@echo "Setting up envtest binaries for Kubernetes version $(ENVTEST_K8S_VERSION)..."
	@"$(ENVTEST)" use $(ENVTEST_K8S_VERSION) --bin-dir "$(LOCALBIN)" -p path || { \
		echo "Error: Failed to set up envtest binaries for version $(ENVTEST_K8S_VERSION)."; \
		exit 1; \
	}

.PHONY: envtest
envtest: $(ENVTEST) ## Download setup-envtest locally if necessary.
$(ENVTEST): $(LOCALBIN)
	$(call go-install-tool,$(ENVTEST),sigs.k8s.io/controller-runtime/tools/setup-envtest,$(ENVTEST_VERSION))

.PHONY: golangci-lint
golangci-lint: $(GOLANGCI_LINT) ## Download golangci-lint locally if necessary.
$(GOLANGCI_LINT): $(LOCALBIN)
	$(call go-install-tool,$(GOLANGCI_LINT),github.com/golangci/golangci-lint/v2/cmd/golangci-lint,$(GOLANGCI_LINT_VERSION))
	@test -f .custom-gcl.yml && { \
		echo "Building custom golangci-lint with plugins..." && \
		$(GOLANGCI_LINT) custom --destination $(LOCALBIN) --name golangci-lint-custom && \
		mv -f $(LOCALBIN)/golangci-lint-custom $(GOLANGCI_LINT); \
	} || true

# go-install-tool will 'go install' any package with custom target and name of binary, if it doesn't exist
# $1 - target path with name of binary
# $2 - package url which can be installed
# $3 - specific version of package
define go-install-tool
@[ -f "$(1)-$(3)" ] && [ "$$(readlink -- "$(1)" 2>/dev/null)" = "$(1)-$(3)" ] || { \
set -e; \
package=$(2)@$(3) ;\
echo "Downloading $${package}" ;\
rm -f "$(1)" ;\
GOBIN="$(LOCALBIN)" go install $${package} ;\
mv "$(LOCALBIN)/$$(basename "$(1)")" "$(1)-$(3)" ;\
} ;\
ln -sf "$$(realpath "$(1)-$(3)")" "$(1)"
endef

define gomodver
$(shell go list -m -f '{{if .Replace}}{{.Replace.Version}}{{else}}{{.Version}}{{end}}' $(1) 2>/dev/null)
endef
