# User guide — Milestone 3: Create (OPI → DPF Ready + OPERATIONAL)

> **Historical reference.** Fresh lab: [user-guide-milestones.md](../user-guide-milestones.md)
> (`dpu-daemon`; the hardware overlay's BlueField-3 rule plus the labeler). Do not apply
> `dataprocessingunit-bf3-hardware.yaml` alongside the daemon-created host CR.

**Order (historical):** [Milestone 1](user-guide-milestone-01-dpf-bringup.md) →
[Milestone 2](user-guide-milestone-02-observe.md) → **this guide**.
Do not start here until M2 VSP + inventory PASS.

**Goal (BlueField-3 only):** OPI `DataProcessingUnit` → adapter-owned DPF
children → DPF `phase=Ready` → OPI `DPFReady=True`, and preferably
`OPERATIONAL=True`.

Lab default: **Kamaji-backed `DPUCluster`**. Paste log:
`working-directory/GOAL-03-create-dpu.md`.

BF-2 is Observe-only (no Create profile in this adapter pin).

---

## Pass criteria

| Check | Want |
|---|---|
| Kamaji | CRD + `kamaji-system` pods Ready |
| `DPUCluster` | `type=kamaji`, Ready (`dpucluster-kamaji-hardware.yaml`) |
| DPF `DPU` | `READY=True`, `PHASE=Ready` |
| OPI | `DPFReady=True` / `AllChildrenReady`, `DPFHardwareCompatible=True` |
| OPERATIONAL | `True` (OVS-DOCA flavor + Argo + Multus path) |

---

## Procedure

### Step 1 — Confirm M1 + M2

```bash
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
# Want VendorOperatorSupported/Ready True

kubectl get dataprocessingunit dh5-bluefield-3 \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
# Want VSP-backed DPFHardwareCompatible (from M2)
```

**Manual / customization after this step:** if M2 was skipped, stop and finish
[Milestone 2](user-guide-milestone-02-observe.md) first.

---

### Step 2 — Host durable prereqs (once per cluster)

Multus belongs in **[M1 Step 0b](user-guide-milestone-01-dpf-bringup.md)** with
cert-manager / Argo — **before** deploying the adapter or DPF. Doing it here
(or later for VF↔SF ping) is how we got CNI circus / NotReady.

```bash
cd ~/opi-nvidia-dpf-adapter

# Argo must watch dpf-operator-system (comma form, NOT [brackets])
make platform-fix-argo-namespaces

# If Multus was skipped in M1: install NOW (careful recipe), then continue.
# Do NOT apply thick multus-daemonset as primary.
make platform-fix-multus   # docs/hardware/multus-k3s.md

kubectl annotate dpuoperatorconfig dpu-operator-config \
  lifecycle.opi.nvidia.com/reconcile="$(date -u +%Y%m%dT%H%M%SZ)" --overwrite

# After flavor apply (step 4): make platform-verify-prereqs
# LCM preflight also Blocks on missing Multus / bad Argo namespaces.
```

**Manual / customization after this step:**

| Item | Lab value / note |
|---|---|
| Argo namespaces | Must be exactly `argocd,dpf-operator-system` |
| Multus | Already from M1 0b; CRD + pods Running + node Ready. Tenant Multus still via DPUService |
| SR-IOV / VF ping | `make verify-host-dpu-ping` after parity; needs Multus already green |
| Verify | `make platform-verify-prereqs` once flavor exists |

---

### Step 3 — Kamaji + `DPUCluster` (keepalived VIP)

```bash
# Do NOT widen k3s service-node-port-range to include 6443
sudo grep -n 'service-node-port-range' /etc/rancher/k3s/config.yaml || echo "ok"

# Prefer LCM H1 (--ensure-dpu-cluster on the hardware overlay): it enables
# kamajiClusterManager, installs/adopts Kamaji, and creates DPUCluster.
# Break-glass below if bringing Kamaji up without the adapter:

make platform-kamaji
kubectl -n dpf-operator-system patch dpfoperatorconfig dpfoperatorconfig --type merge \
  -p '{"spec":{"kamajiClusterManager":{"disable":false},"staticClusterManager":{"disable":true}}}'

kubectl apply -f config/samples/dpucluster-kamaji-hardware.yaml
kubectl -n dpf-operator-system get dpucluster dpu-cluster-1 -w
# Want READY=True; VIP on br-dpu (lab: 172.22.1.200)
ip -4 addr show br-dpu | grep 172.22.1.200
```

**Manual / customization after this step:**

| Item | Lab (dh5) | Change if needed |
|---|---|---|
| VIP | `172.22.1.200` on `br-dpu` | Free IP on host OOB L2 — never BF OOB `172.22.3.5`, never tgen1 `172.22.1.100` |
| keepalived selector | `control-plane: "true"` | Required on k3s (NVIDIA `""` → 0 pods) |
| Endpoint | VIP:`NodePort` (e.g. `:31628`) | Not host `:6443` |
| Static → Kamaji | See Appendix | Delete OPI DPU before swapping `DPUCluster` |

---

### Step 4 — OVS-DOCA lab flavor (immutable — before Create)

```bash
kubectl apply -f config/samples/dpuflavor-bf3-hardware.yaml
# name: dpf-lab-ovs-flavor (hugepages + OVS_DOCA=yes)
```

**Manual / customization after this step:** Flavor specs are **immutable**.
Re-flash / recreate needs a new flavor name or delete+recreate the Flavor CR
(only when no DPU references it). FieldMapping also stamps the same settings
onto newly created default flavors.

---

### Step 5 — Create (OPI sample)

> **Hand-applied CR only when `dpu-daemon` is not running.** With the
> PR 7 operator and `dpu=true` on the node, `dpu-daemon` creates the host
> `DataProcessingUnit` and deletes any other host CR for the node. Applying
> the sample as well gives DPF two DPUs for one card. For that flow use
> [user-guide-milestones.md](../user-guide-milestones.md). The lab
> overlay ships the BlueField-3 rule, and the labeler sets `dpu=true` after
> the flavor exists.

```bash
kubectl apply -f config/samples/dataprocessingunit-bf3-hardware.yaml
# annotation: dpu.nvidia.com/flavor=dpf-lab-ovs-flavor

# kubectl -w allows only ONE resource type (not dpu,bfb together)
kubectl -n dpf-operator-system get dpu,bfb -o wide
kubectl -n dpf-operator-system get dpu -o wide -w
# other terminal / after Ctrl+C: kubectl -n dpf-operator-system get bfb -o wide -w
# Phases: BFB → OS Installing → Rebooting → …
# Do NOT jump to Step 7 yet. After Rebooting, do Step 6 (post-reboot ops).
```

**Manual / customization after this step:**

| Item | Note |
|---|---|
| Host reboot / SLR | Adapter never runs `mlxfwreset`; operator runs MFT when DPF asks |
| Expect flash + reboot | No supported skip of OS install / reboot on this Create path |

---

### Step 6 — Post-reboot ops (required between Create and Join)

Do this **after** BFB reboot / when phase is `DPU Cluster Config` or join is
stuck — **before** treating tenant `kubectl get nodes` as the pass gate.
Lab paste detail: `working-directory/GOAL-03-create-dpu.md`
(“After BFB reboot — access”).

#### 6a — Discover the new DPU OOB IP

Static `172.22.3.5` is often **gone**. OOB is usually **DHCP** on `br-comm-ch`.

```bash
# On host — neighbors on the OOB bridge (ignore host .1.5 and VIP .1.200)
ip -4 neigh show dev br-dpu
ip -4 neigh show dev br-dpu | grep -i reach
```

If unclear, use rshim console (also needed for password):

```bash
screen /dev/rshim0/console
# if busy: screen -ls ; screen -X -S <id> quit
```

On the DPU:

```bash
ip -4 -br addr
# note br-comm-ch address → <dpu-oob-ip>
```

```bash
# From host
ping -c2 <dpu-oob-ip>
```

#### 6b — Password change (do not skip)

Image default `ubuntu` / `ubuntu` often has **expire=True**. First login must
set a new password (≥12 chars on this lab). Prefer rshim if SSH IP is unknown.

1. Login `ubuntu` / `ubuntu` (console or `ssh ubuntu@<dpu-oob-ip>`).
2. When prompted to change password: current `ubuntu` → new → confirm.
3. Remember the **new** password for strip / later SSH. Do not keep using
   `ubuntu`/`ubuntu` after this.

#### 6c — Kubelet 1.35-field strip (H3)

Kamaji may inject kubelet fields BF kubelet 1.34.x rejects → `NodeNotFound`
/ kubelet crash. **H3:** lab/mapping `DPUFlavor` `configFiles` install
`opi-strip-kubelet-1.35.timer` on the BF at flash time; it strips those
fields after join without host SSH. ConfigMap patches are not durable.
Already-flashed cards need a new flavor + reflash to pick up H3.

Break-glass (pre-H3 flash or timer missing; host needs `sshpass`):

```bash
#   sudo apt-get install -y sshpass
cd ~/opi-nvidia-dpf-adapter
DPU_HOST=<dpu-oob-ip> DPU_USER=ubuntu DPU_PASS='<new-password>' \
  make strip-bf-kubelet-config
```

Or by hand on the DPU: remove top-level `crashLoopBackOff:` and
`imagePullCredentialsVerificationPolicy:` from `/var/lib/kubelet/config.yaml`,
then `sudo systemctl restart kubelet`.

---

### Step 7 — Join / Ready / OPERATIONAL

Only after Step 6 (reachable OOB + password + strip if join stuck):

```bash
# Tenant nodes (secret key admin.conf)
kubectl -n dpf-operator-system get secret dpu-cluster-1-admin-kubeconfig \
  -o jsonpath='{.data.admin\.conf}' | base64 -d > /tmp/dpu-cluster-1.kubeconfig
KUBECONFIG=/tmp/dpu-cluster-1.kubeconfig kubectl get nodes -o wide

kubectl get dataprocessingunit dh5-bluefield-3 \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
kubectl -n dpf-operator-system get dpu dh5-bluefield-3 -o wide
# Want READY=True OPERATIONAL=True PHASE=Ready
```

**Manual / customization after this step:**

| Symptom | Action |
|---|---|
| Still `NodeNotFound` / kubelet crash | Re-check Step 6c with **current** OOB IP + **new** password |
| DPUServices Pending / Argo empty Sync | Re-run `make platform-fix-argo-namespaces` |
| `OPERATIONAL` stale after OVS fixed | `kubectl -n dpf-operator-system rollout restart deploy/dpf-provisioning-controller-manager` |

---

### Step 8 — Milestone 3 PASS

All Pass criteria rows green. Lab details:
`working-directory/GOAL-03-create-dpu.md`.

---

### Step 9 — SFC PASS: ServiceFunctionChain → DPUService graph

The lab run order is [user-guide-milestones.md](../user-guide-milestones.md).
Milestone 1 brings up DPF, Kamaji, and the DPU cluster. Milestone 2 is the
host-pod ↔ DPU-pod ping (`make verify-host-dpu-ping`). This step is not that
ping. The HBN / `mybrhbn` / `bf_sf: "4"` notes below describe an older sample.
The current service-chain mapping emits `<nf>-in` and `<nf>-out` on
`dpf-operator-system/mybrsfc` (override with annotation `dpu.nvidia.com/sfc-nad`)
and sets `nvidia.com/bf_sf: "2"`.

**Pass criteria (after M3 Create / `OPERATIONAL=True`):**

| Check | Want |
|---|---|
| Chart-capable OPI SFC CRD | `chart` on `NetworkFunction` (pin / [dpu-operator#8](https://github.com/opiproject/dpu-operator/pull/8) until merge) |
| Children | `DPUService` + `DPUServiceInterface` + `DPUServiceChain` for each chart NF |
| Status | SFC `DPFReady=True` (children Ready; NGC pull + Argo sync) |
| Image-only NFs | Skipped by mapping (no DPUService) |

**Lab HBN pitfalls (dh5, baked into sample + FieldMapping):**

| Symptom | Fix |
|---|---|
| Argo `chart "hbn" version "v26.4.0" not found` | Chart is **`doca-hbn` / `3.4.0`**, not DPF TAG |
| Multus `NAD default not found` / `deviceID is not set` | Interface network **`dpf-operator-system/mybrhbn`** + Helm **`values.resources.nvidia.com/bf_sf`** |
| Mapping overwrites live patches | Redeploy adapter so ConfigMap `/mappings` has the fixed FieldMapping |
| Adapter `unknown field "status.conditions"`; no `DPFReady` | Live OPI SFC CRD has empty `status`; `verify-sfc-legacy` applies `test/e2e/crds/opi/config.openshift.io_servicefunctionchains.yaml` |
| Host Multus CrashLoop / VF not in pod; or node NotReady after enabling Multus | Use **careful recipe** `docs/hardware/multus-k3s.md` / `make platform-fix-multus` (`rke2-multus` + k3s CNI paths). Do **not** hand-roll thick `multus-shim` as primary. |
| Host NAD exists but no `openshift.io/dpu` / no SR-IOV allocatable | NAD CRD alone is not enough — need device plugin + Multus (`PHASE=1` + careful Multus). Do not use netns as the goal. |
| Tenant `ping-dpu` sandbox: `nv-ipam` / `no pool provided` | Stock `mybrsfc` nests `ipam.type=nv-ipam` with no pool. Use lab NAD `04a-dpu-nad-mybrsfc-ovs.yaml` (ovs/dpdk on `br-sfc`, no IPAM — like `mybrhbn`). |
| Host↔DPU `net1` IPs up but ping Destination Host Unreachable | Empty OF on `br-sfc` + `fail_mode=secure`. Fix: `DPUServiceChain` (`verify-host-dpu-ping` / `08-vf-to-ping-sf-chain.yaml`). Do not use manual `NORMAL` on the happy path. |

Prereqs: `make platform-verify-prereqs`, adapter Running with current mappings, then:

```bash
make verify-sfc-legacy
# or manually:
kubectl apply -f config/samples/servicefunctionchain-hardware.yaml
kubectl get dpuservice,dpuserviceinterface,dpuservicechain -A
kubectl get servicefunctionchain hbn-lab-chain -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
```

Image-only NFs are skipped by the mapping. Record results in
`working-directory/GOAL-03-create-dpu.md`.

---

## Appendix — Troubleshooting (Create)

### How / why Kamaji on dh5 (short)

| Plane | Endpoint | Role |
|---|---|---|
| Host k3s | `172.22.1.5:6443` | OPI adapter, DPF managers, Kamaji pods |
| DPU tenant | VIP `172.22.1.200` → NodePort | DPU kubelet joins **this** |

Never use NodePort `6443` on k3s. Full narrative: GOAL-03 *How / why Kamaji*.

### Static → Kamaji cutover

1. `make platform-kamaji`
2. Patch `kamajiClusterManager.disable=false`, `staticClusterManager.disable=true` (the LCM does this when `--ensure-dpu-cluster` is set)
3. Delete OPI `DataProcessingUnit` first, then static `DPUCluster` + kubeconfig secret
4. Apply `dpucluster-kamaji-hardware.yaml`; re-apply BF-3 sample

### Join stuck: kubelet config skew (Kamaji 1.35 fields / BF kubelet 1.34.x)

Prefer H3 on-BF timer from the lab/mapping DPUFlavor. Break-glass:

```bash
DPU_HOST=<dpu-oob-ip> DPU_USER=ubuntu DPU_PASS=ubuntu make strip-bf-kubelet-config
```

Or by hand: remove top-level `crashLoopBackOff:` and
`imagePullCredentialsVerificationPolicy:` from
`/var/lib/kubelet/config.yaml`, then `systemctl restart kubelet`.

Tenant ConfigMap patches are not durable (Kamaji reconciles). Upstream
clastix/kamaji#1084 (auto-strip for &lt;1.35) was **closed without merge**.
Keep the on-node strip until NVIDIA’s Kamaji chart or a newer BFB kubelet
removes the skew. See [cleanup-backlog.md](cleanup-backlog.md).

### OVS / OPERATIONAL break-glass (if flavor was not applied)

```bash
# On DPU
sudo doca-hugepages config --app ovs-doca --size 2048 --num 512 --force
sudo doca-hugepages reload
# mlnx-ovs.conf: OVS_DOCA="yes", CREATE_OVS_BRIDGES="no"
sudo systemctl restart ovsdb-server ovs-vswitchd openvswitch-switch
# On host
kubectl -n dpf-operator-system rollout restart deploy/dpf-provisioning-controller-manager
```

Prefer preventing this via `dpuflavor-bf3-hardware.yaml` (step 4).

### Durable circus vs one-time ops

| Item | Every Create? | Where fixed |
|---|---|---|
| keepalived / VIP / `control-plane: "true"` | No | `dpucluster-kamaji-hardware.yaml` |
| Argo comma namespaces | No | `make platform-fix-argo-namespaces` |
| Host Multus CRD | No | Step 2 |
| OVS-DOCA + hugepages | No if flavor applied | `dpuflavor-bf3-hardware.yaml` + mapping |
| OOB rediscover + password change | Yes (ops) | **Step 6** after every Create flash |
| Kubelet 1.35-field strip (H3) | Until NVIDIA Kamaji/BFB removes skew (#1084 rejected) | DPUFlavor on-BF timer; break-glass Step 6c / `make strip-bf-kubelet-config` |

---

## Related

| Doc | Role |
|---|---|
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | M1 |
| [user-guide-milestone-02-observe.md](user-guide-milestone-02-observe.md) | M2 (**previous**) |
| [user-guide-teardown.md](../user-guide-teardown.md) | Clean-up / Create retry levels |
| [adapter-overview.md](../adapter-overview.md) | What the adapter is / roadmap |
| `working-directory/GOAL-03-create-dpu.md` | Lab paste + results |
