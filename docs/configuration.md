# Configuration

What stays the same on every BlueField-3 install, and what you change before
`make platform-prepare` on a machine that is not dh5.

Developer steps, scripts, and the full parameter list:
[developer-workflow.md](developer-workflow.md).
dh5 paste runbook: [user-guide-milestones.md](user-guide-milestones.md).

## Generic

Leave these alone. They are the product, not the lab.

| Item | Value |
|---|---|
| `DpuOperatorConfig.spec.vendor` | `nvidia` |
| Lifecycle annotations | `lifecycle.opi.nvidia.com/vendor: nvidia` and `vendor-operator-version: v26.4.0` |
| `VendorProvider/nvidia` detection | PCI vendor `15b3`, devices `a2dc` and `a2dd`, exclude `c2d3`, `productName: BlueField-3`, `platformName: nvidia-bluefield` |
| Host `DataProcessingUnit` | Created by `dpu-daemon`. Name is `nvidia-bluefield-<serial>-host`. Do not apply a second one |
| Pod device | `openshift.io/dpu` |
| Attach NAD | `default-sriov-net` |
| Default chain | `opi-default-<dpu-name>` and uplink `opi-<dpu-name>-p0` |
| User chain API | `ServiceFunctionChain` |
| DPF | Unmodified. Support window `[v26.4.0, v27.0.0)` |
| VF pool | PF0, VF1 onward. VF0 is DPF's management channel. Nothing writes `sriov_numvfs` |

`dpu-daemon` selects the bare node label `dpu=true`. Node Feature Discovery
stores a rule label `dpu` as `feature.node.kubernetes.io/dpu`. The adapter
labeler copies that onto bare `dpu=true`, and only after the configured
DPUCluster reports Ready and the DPUFlavor exists. On the hardware overlay those
are `dpu-cluster-1` and `dpf-lab-ovs-flavor` in `dpf-operator-system`. Label
the node by hand only when NFD is not installed.

## Not supported on BlueField-3

These VF attributes cannot be set on a BlueField-3 host VF. The mlx5 driver
returns `Operation not permitted` for each. `dpu-cni` applies one only when the
attach NAD sets it, so leave all of them unset in `default-sriov-net`, and in any
NAD that attaches to an `openshift.io/dpu` device:

| NAD option | Result on BlueField-3 |
|---|---|
| `spoofchk` | Not permitted |
| `trust` | Not permitted |
| `link_state` | Not permitted |
| `min_tx_rate` | Not permitted |
| `max_tx_rate` | Not permitted |

The default `default-sriov-net` sets none of these. A VF MAC and `vlan` 0 are
accepted. `make verify-vf-attach` fails if the NAD sets any of the five.

## Lab-specific

Change these for another host, another registry, or another OOB network.
dh5 is the value this tree ships with.

| What | dh5 | Where to change it |
|---|---|---|
| Image registry | `docker.io/sknrao` | `REGISTRY` on `make operator-build-push`, `make hardware-bringup`, and `make sample-push-ping-sf-chart` |
| Operator image tag | `:dev` | The build-push target |
| Adapter image | `docker.io/sknrao/opi-nvidia-dpf-adapter:spi-sfc-e2e` | `IMG` |
| BFB URL | Ubuntu 24.04 bundle `bf-bundle-3.4.0-92_26.04` on `content.mellanox.com` | `dpf.bfbURL` in `config/versions.yaml`. The hardware overlay does not pass it. `--vsp-bfb-url` overrides the pin |
| DPU flavor | `dpf-lab-ovs-flavor` | `config/samples/dpuflavor-bf3-hardware.yaml` and `--vsp-flavor` in the manager patch. nvconfig must match the card's running firmware |
| OOB bridge | `br-dpu`, created by netplan on dh5 so it survives reboot | Lab overlay `--dpu-cluster-bridge=br-dpu` (H1). Env `DPUCLUSTER_BRIDGE` for bring-up waits. DPF does not create this bridge |
| API VIP | `172.22.1.200` on that bridge | Lab overlay `--dpu-cluster-vip=172.22.1.200` (H1). Sample YAML kept as break-glass. Must be free on the OOB L2. Not the BlueField OOB address |
| Ensure Kamaji + DPUCluster | on (hardware overlay) | `--ensure-dpu-cluster` plus VIP/bridge. Kind profile leaves it off. Pins in `config/versions.yaml` `kamaji:` |
| Kubelet skew (H3) | On-BF `opi-strip-kubelet-1.35.timer` from lab/mapping DPUFlavor | Break-glass: `DPU_HOST`/`DPU_PASS` + `make strip-bf-kubelet-config`. Prefixed cards need reflash for the timer |
| Argo application namespaces | `argocd,dpf-operator-system` | The Helm set in `scripts/platform/prepare-cluster.sh` |
| Ping chart | `oci://registry-1.docker.io/sknrao`, chart `ping-sf`, `0.1.0` | `config/samples/vf-sf-ping/07-ping-sf-dpuservice.yaml`. Milestone 2 only |
| Ping addresses | host `10.10.10.2/24`, DPU `10.10.10.1/24` | `HOST_IP` and `DPU_IP` for `verify-host-dpu-ping` |
| Parity / C7 chart | `oci://registry-1.docker.io/sknrao`, chart `parity-fw`, `0.1.0` | `make sample-push-parity-fw-chart`; override `CHART_REPO` / `CHART_NAME` / `CHART_VERSION` on `verify-sfc-chain` |
| Ready-status patch | `scripts/debug/u4-ready-only.patch` on the lab operator branch only | Not part of PR 7 or PR 8 |

## k3s only

dh5 is k3s. These are not required on a cluster whose CNI bin directory is
`/var/lib/cni/bin` and whose Multus looks there.

| What | Why | Where |
|---|---|---|
| Multus via the rke2-multus HelmChart | A thick Multus primary under `/etc/cni/net.d` made the node NotReady | `scripts/platform/fix-multus-k3s.sh`, [hardware/multus-k3s.md](hardware/multus-k3s.md) |
| whereabouts `v0.9.4` in `/opt/cni/bin` and `/var/lib/rancher/k3s/data/cni` | `default-sriov-net` uses whereabouts. k3s Multus reads the data dir | `scripts/platform/install-whereabouts.sh` |
| `dpu-daemon` `runAsUser: 0` | The image is uid 65532 and cannot write `dpu-cni` into a root-owned `/opt/cni/bin` | `scripts/platform/patch-dpu-daemon.sh` |
| Extra hostPath mounts of `/opt/cni` and the k3s CNI dir | The daemon runs IPAM with `CNI_PATH=/opt/cni/bin`, but the stock mount is host `/opt/cni` at `/var/lib/cni` | Same script |
| `sriov` copied into the k3s CNI dir | Milestone 2's SR-IOV CNI install writes `/opt/cni/bin` only | `scripts/e2e/verify-host-dpu-ping.sh` |

The VSP `hostNetwork: true` and health port `18082` are in the hardware overlay
because `dpu-daemon` is hostNetwork and already binds `:8082`. Any install
where both pods share the host network needs that port move. It is not
specific to the dh5 addresses.
