# Fresh lab run

Run this on dh5, as root, from `~/opi-nvidia-dpf-adapter`.
Images go to `docker.io/sknrao`. Operator images are tagged `:dev`.
The adapter image is `docker.io/sknrao/opi-nvidia-dpf-adapter:spi-sfc-e2e`.

## 1. Clear the operators, leave k3s

```bash
cd ~/opi-nvidia-dpf-adapter
make lab-teardown-full
kubectl get nodes
```

The node must be Ready. This deletes the DPU. The create in step 5
installs an OS and reboots the host.

## 2. Put this tree and the operator tree on dh5

`~/opi-nvidia-dpf-adapter` must be this tree. It contains
`lab-prepare-cluster`, `lab-milestone-01-cluster`, and
`lab-milestone-02-ping`.

`~/dpu-operator` must contain both open pull requests plus the lab-only
Ready-status patch. The pull requests diverged, so check out neither one
on its own.

```bash
cd ~/dpu-operator
git fetch origin
git checkout -B lab/spi-sfc-e2e origin/feat/vendor-provider-spi
git merge origin/feat/sfc-helm-chart
git apply ~/opi-nvidia-dpf-adapter/hack/lab-u4-ready-only.patch
```

Do not push that patch onto either pull request.

## 3. Build and push the operator images

```bash
cd ~/opi-nvidia-dpf-adapter
docker login -u sknrao
REGISTRY=docker.io/sknrao DPU_OPERATOR_DIR=~/dpu-operator \
  make lab-build-push-dpu-operator
```

Want `OK dpu-operator`, `OK dpu-daemon`, and `OK network-resources-injector`.

## 4. Prepare the cluster

```bash
make lab-prepare-cluster
```

This installs cert-manager, Argo CD, and Node Feature Discovery, creates
`br-dpu`, and installs Multus. It does not install Kamaji or DPF.
Want `OK lab-prepare-cluster` and the node still Ready.

## 5. Milestone 1 — install the DPU cluster

```bash
ALLOW_OS_INSTALL=1 REGISTRY=docker.io/sknrao \
  DPU_OPERATOR_DIR=~/dpu-operator make lab-milestone-01-cluster
```

This deploys `dpu-operator`, builds and pushes the adapter image if Hub
does not already have it, installs DPF through the adapter, installs
Kamaji, creates the `DPUCluster`, and applies the BlueField-3
`DataProcessingUnit`. The host reboots while the BFB installs.

## 6. After you set the new password

On the rshim console the first login is `ubuntu` / `ubuntu`. Set the new
password there. From the host, the new OOB address is a neighbor on
`br-dpu`:

```bash
ip -4 neigh show dev br-dpu
```

Then run milestone 1 again. Do not set `ALLOW_OS_INSTALL` this time. The
DPU object already exists, so this run does not apply a BFB. It strips
the kubelet config and waits for the tenant node.

```bash
DPU_HOST=<dpu-oob-ip> DPU_USER=ubuntu DPU_PASS='<new-password>' \
  make lab-milestone-01-cluster
```

Stop when it prints `OK milestone 1`. `kubectl get dpu -n dpf-operator-system`
is `Ready`, and `kubectl --kubeconfig=/tmp/dpu-cluster.kubeconfig get nodes`
shows the DPU node Ready.

## 7. Push the ping chart, then milestone 2

```bash
docker login -u sknrao
helm registry login registry-1.docker.io -u sknrao
REGISTRY=docker.io/sknrao make lab-push-ping-sf-chart
make lab-milestone-02-ping
```

`07-ping-sf-dpuservice.yaml` already points at
`oci://registry-1.docker.io/sknrao`.

## 8. After milestone 2

`OK milestone 2` and three ping replies is the end of this test.
`ping-host` on the host is `10.10.10.2/24`. The DPU pod is `10.10.10.1/24`.
The script leaves `ping-host`, `pf0vf10-rep`, `ping-sf`, and
`vf10-to-ping-sf` in place. Do not run `make lab-teardown-full` and do not
run `make lab-vf-sf-ping`.
