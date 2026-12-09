# Fresh hardware bring-up

**Developers only** (not end users of dpu-operator). Prefer the ordered
overview in [developer-workflow.md](developer-workflow.md); this page is the
dh5 paste runbook.

Run this on dh5, as root, from `~/opi-nvidia-dpf-adapter`.
Images go to `docker.io/sknrao`. Operator images are tagged `:dev`.
The adapter image is `docker.io/sknrao/opi-nvidia-dpf-adapter:spi-sfc-e2e`.
Another site: change the values in [configuration.md](configuration.md) first.

Before milestone 1, explicitly build and push the adapter test image when
you are iterating on this repo (`make adapter-build-push` / step 3 in the
developer workflow). `hardware-bringup` can also build it if Hub lacks the
tag; do not rely on that when you need a known fresh digest.

## What this run covers

- Milestone 1 (steps 5 and 6) brings up DPF, Kamaji and the DPU cluster
  through the new operator and adapter images. `dpu-daemon` creates the
  host `DataProcessingUnit`; nothing applies one by hand.
- `make verify-parity` (step 7) is the check of the new flow: daemon
  Ready, default chain, pod attach through the OPI CNI, SFC.
- Milestone 2 (step 8) is an optional workload smoke test next to that
  default chain (Multus host VF + `DPUService` `ping-sf` + chain). Proven
  on dh5 after a green step 7; run step 7 first.

Not exercised: `dpu-operator` starting the adapter itself. The adapter is
installed from this tree with `make deploy`, and it registers
`VendorProvider/nvidia` before the `DpuOperatorConfig` is applied, so the
operator skips its own companion Deployment. `spec.vendor: nvidia` is set,
so the operator does wait on `VendorProvider/nvidia` being Available. Loading
the companion needs a separate run with the adapter image set on the
operator and no `make deploy`.

## 1. Clear the operators, leave k3s

```bash
cd ~/opi-nvidia-dpf-adapter
make teardown
kubectl get nodes
```

The node must be Ready. This deletes the DPU and the flash trigger rule
`opi-nvidia-bluefield-dpu`. The create in step 5 installs an OS and
reboots the host.

## 2. Put this tree and the operator tree on dh5

`~/opi-nvidia-dpf-adapter` must be this tree, copied or pulled again after
the latest changes. It contains `platform-prepare`,
`hardware-bringup`, `verify-host-dpu-ping`, and a working
`scripts/debug/u4-ready-only.patch`. A copy from before the fix is corrupt.

`~/dpu-operator` must contain both open pull requests plus the lab-only
Ready-status patch. The pull requests diverged, so check out neither one
on its own.

```bash
cd ~/dpu-operator
git fetch origin
git checkout -B lab/spi-sfc-e2e origin/feat/vendor-provider-spi
git merge origin/feat/sfc-helm-chart
git apply --check ~/opi-nvidia-dpf-adapter/scripts/debug/u4-ready-only.patch
git apply ~/opi-nvidia-dpf-adapter/scripts/debug/u4-ready-only.patch
git diff --stat
```

`git diff --stat` must show only `internal/daemon/daemon.go`. Do not push
that patch onto either pull request.

## 3. Build and push the operator images

```bash
cd ~/opi-nvidia-dpf-adapter
docker login -u sknrao
REGISTRY=docker.io/sknrao DPU_OPERATOR_DIR=~/dpu-operator \
  make operator-build-push
```

Want `OK dpu-operator`, `OK dpu-daemon`, and `OK network-resources-injector`.

## 4. Prepare the cluster

```bash
make platform-prepare
```

This installs cert-manager, Argo CD, and Node Feature Discovery, creates
`br-dpu`, and ensures Multus. If Multus is already healthy it is left alone
(no k3s restart). It does not install Kamaji or DPF.
Want `OK platform-prepare` and the node still Ready.

Do **not** force a Multus reinstall unless Multus is broken. A reinstall that
restarts k3s repeatedly can wedge containerd (`NodeStatusUnknown`). Manual
Multus rollback only: `bash ./scripts/platform/fix-multus-k3s.sh rollback`.

## 5. Milestone 1 — install the DPU cluster

```bash
ALLOW_OS_INSTALL=1 REGISTRY=docker.io/sknrao \
  DPU_OPERATOR_DIR=~/dpu-operator make hardware-bringup
```

This deploys `dpu-operator`, builds and pushes the adapter image if Hub
does not already have it, applies the `DpuOperatorConfig` with
`spec.vendor: nvidia`, installs DPF, then (H1) LCM installs/adopts Kamaji
and creates the Kamaji `DPUCluster` from hardware overlay flags
(`--ensure-dpu-cluster`, VIP `172.22.1.200`, bridge `br-dpu`). No separate
`make platform-kamaji` or hand-applied `dpucluster-kamaji-hardware.yaml` on the
happy path. Watch `VendorDPUClusterReady` on the config. The hardware overlay
already includes the BlueField-3 NodeFeatureRule. The flavor is not
applied yet, so the labeler does not set `dpu=true` and nothing is flashed.

The script then patches `dpu-daemon` (uid 0 and the CNI hostPaths) and
applies `dpf-lab-ovs-flavor`. That opens the labeler's gate. The labeler
sets `dpu=true`, `dpu-daemon` creates `nvidia-bluefield-<serial>-host`, the
adapter VSP annotates it, DPF creates the `DPU`, and the host reboots while
the BFB installs.

Do not apply `config/samples/dataprocessingunit-bf3-hardware.yaml`. The daemon
deletes a host CR for its node that it did not create, and DPF would see
two DPUs for one card. The script refuses to start the flash if a
hand-applied host CR exists, and stops if two host CRs appear.

## 6. After you set the new password

On the rshim console the first login is `ubuntu` / `ubuntu`. Set the new
password there. From the host, the new OOB address is a neighbor on
`br-dpu`:

```bash
ip -4 neigh show dev br-dpu
```

Then run milestone 1 again. Do not set `ALLOW_OS_INSTALL` this time. The
DPU object already exists, so this run does not apply a BFB. H3: a
greenfield flash with the lab/mapping DPUFlavor installs an on-BF timer
that strips Kamaji’s 1.35-only kubelet fields. If the card was flashed
before H3, pass OOB credentials so the script can fall back to
`strip-bf-kubelet-config` while waiting for Ready.

```bash
DPU_HOST=<dpu-oob-ip> DPU_USER=ubuntu DPU_PASS='<new-password>' \
  make hardware-bringup
```

Stop when it prints `OK milestone 1`. These must hold:

```bash
kubectl get dataprocessingunit -A     # exactly one, nvidia-bluefield-<serial>-host
kubectl get dpu -n dpf-operator-system   # Ready
kubectl --kubeconfig=/tmp/dpu-cluster.kubeconfig get nodes   # DPU node Ready
```

If `dataprocessingunit` lists two, delete the one that is not the
daemon-created name before going on.

## 7. Check the new flow

```bash
make verify-parity
```

This does not delete a DPU, change a BFB, or reboot the host. It checks
that the daemon-created CR is Ready and DPFReady, that a daemon restart
keeps the DPF DPU and `DPFReady`, that the default chain and `p0`
interface exist, that `dpu-cni` is on the host, that a pod with
`default-sriov-net` attaches, and that a `ServiceFunctionChain` works.

- As root, the script first runs `platform-install-whereabouts` and
  `platform-patch-dpu-daemon` (idempotent). Those are also part of
  `platform-prepare` / hardware-bringup. `default-sriov-net` needs the
  whereabouts binary in `/opt/cni/bin` **and**
  `/var/lib/rancher/k3s/data/cni`, plus the DaemonSet; the daemon needs
  hostPath mounts so `CNI_PATH=/opt/cni/bin` sees that binary inside the
  pod. Manifests live under `config/samples/whereabouts/` (pinned
  v0.9.4). Optional offline binary: `WHEREABOUTS_BIN=/path/to/whereabouts`.
- `dpu-cni` is copied to the host by `dpu-daemon` when it starts. If the
  check fails, read the daemon logs.
- The SFC section needs a reachable chart. Set `CHART_REPO`, `CHART_NAME`
  and `CHART_VERSION`; the default repo is a placeholder. The stock
  `mybrsfc` NAD has no IPAM pool on dh5; see the script header for
  `SFC_NAD`.
- Lab overlay sets `imagePullPolicy: Always` on the VSP **and** the
  controller manager so a reused `:spi-sfc-e2e` tag does not leave the
  manager on a stale digest (missing `opi-default` / `p0`).

Record the `PASSED` and `FAILED` counts and any `FAIL` lines.

## 8. Milestone 2 — optional workload smoke test

Run this only after step 7. It applies Multus host VF + `DPUService`
`ping-sf` + `DPUServiceChain` next to the adapter default chain. dh5: PASS
(3/3 pings under `fail_mode=secure`).

Delete the step 7 pods and `ServiceFunctionChain` first:

```bash
kubectl delete pod parity-a parity-b --ignore-not-found
kubectl delete servicefunctionchain parity-sfc --ignore-not-found
```

```bash
docker login -u sknrao
helm registry login registry-1.docker.io -u sknrao
REGISTRY=docker.io/sknrao make sample-push-ping-sf-chart
make verify-host-dpu-ping
```

`07-ping-sf-dpuservice.yaml` already points at
`oci://registry-1.docker.io/sknrao`.

## 9. After milestone 2

`OK milestone 2` and three ping replies is the end of this test.
`ping-host` on the host is `10.10.10.2/24`. The DPU pod is `10.10.10.1/24`.
The script leaves `ping-host`, `pf0vf10-rep`, `ping-sf`, and
`vf10-to-ping-sf` in place. Do not run `make teardown` and do not
run `make verify-vf-sf-ping-legacy`.
