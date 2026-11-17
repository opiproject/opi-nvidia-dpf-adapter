# dh5 lab network (plain language)

Companion to the in-chat one-picture diagram (orange = ping, purple = management).  
Cluster inventory (pods, namespaces, CRs): [lab-cluster-inventory-dh5.md](lab-cluster-inventory-dh5.md).

**Current ping path:** `make lab-milestone-02-ping` — host `ping-host` ↔ DPU
`DPUService` `ping-sf` (not a raw Multus `ping-dpu`). Diagram below still
names the SF/`net1` role; the workload today is the `ping-sf` pod.

Only three kinds of things: **Bridge**, **Interface**, **Pod**.

---

## One picture

```text
┌── HOST dh5 ──────────────────────────────────────────────────────────┐
│                                                                      │
│  Bridge: br-dpu                      Pod: ping-host                  │
│    172.22.1.5 · VIP 172.22.1.200       Interface net1  10.10.10.2   │
│    1. Interface eno12399np0                    │                     │
│    2. Interface enp13s0f0v0                    │ uses                │
│              │                                 ▼                     │
│              │                        Interface enp13s0f0v10         │
└──────────────┼─────────────────────────────────┼─────────────────────┘
               │ purple: management              │ orange: PCIe (ping)
               ▼                                 ▼
┌── DPU BlueField ───────────────────────────────┼─────────────────────┐
│              │                                 │                     │
│  Interface pf0vf0                    Interface pf0vf10               │
│              │                                 │                     │
│              ▼                                 ▼                     │
│  Bridge: br-comm-ch              Bridge: br-sfc  (dataplane hub)     │
│    Member: pf0vf0                  + Interface p0                    │
│    Local: 172.22.222.8                     │                         │
│         │                                  │                         │
│         │                         Interface en3f0pf0sf16             │
│         │                                  │                         │
│  Bridge: br-hbn ←──patch──→ br-sfc         ▼                         │
│  (HBN · not on ping)              Pod: ping-sf (DPUService)          │
│                                     Interface net1  10.10.10.1       │
└──────────────────────────────────────────────────────────────────────┘
```

---

## FAQ

### 1. What kind of connection is `enp13s0f0v0` ↔ `pf0vf0` and `enp13s0f0v10` ↔ `pf0vf10`?

**Not an Ethernet cable.** Both pairs are the **same SR-IOV Virtual Function (VF)** seen from two sides of the BlueField:

| Host name | DPU name | Meaning |
|---|---|---|
| `enp13s0f0v0` | `pf0vf0` | VF 0 — management path into the card |
| `enp13s0f0v10` | `pf0vf10` | VF 10 — ping dataplane |

- **Host** sees a normal Linux interface (`enp13s0f0vN`).
- **DPU** sees the **representor** for that VF (`pf0vfN`) and can put it on a bridge.
- The link between them is **PCIe SR-IOV** (inside the server / card), not a switch port.

Same idea for both pairs; only the VF index (0 vs 10) and which bridge they join differ.

### 2. Do we know the MAC addresses of all interfaces?

**Partial — from the dh5 ping session.** Not a full inventory of every port.

| Where | Interface | MAC (as observed) | Notes |
|---|---|---|---|
| Host / pod | `ping-host` net1 / VF10 | `0e:2b:b7:af:38:e2` | Seen in FDB + pod |
| DPU | `pf0vf10` | `aa:1d:f2:38:f6:a7` | Representor `mac_in_use` |
| DPU / pod | `ping-sf` / early `ping-dpu` net1 | `1e:5c:a0:28:0a:3b` | OVS `iface-mac` / FDB (example from early session) |
| DPU | `en3f0pf0sf16` | `1e:f5:c2:39:78:69` | SF `mac_in_use` (netdev ≠ pod MAC) |
| DPU | `br-sfc` | `9c:63:c0:e4:b7:e0` | Bridge device |
| Host | `eno12399np0`, `enp13s0f0v0`, `br-dpu` | *not recorded* | Run dump below |
| DPU | `pf0vf0`, `br-comm-ch`, `p0`, `br-hbn` | *not recorded* | Run dump below |

Collect a full table:

```bash
# Host
ip -br link

# DPU
ip -br link
sudo ovs-vsctl --columns=name,mac_in_use,external_ids list Interface
```

### 3. Who creates and manages SFs (example: `en3f0pf0sf16`)?

**Scalable Functions (SFs)** are BlueField ports (not host SR-IOV VFs).

#### In *our* lab process — when did `en3f0pf0sf16` appear?

| When | What happened to this SF |
|---|---|
| **Earlier (Create / DPU Ready)** — flavor + DPF on the card | SF **pool** already exists on the DPU (`en3f0pf0sf0`…`sf19`, etc.). Device plugin advertises `nvidia.com/bf_sf` (we saw **19** allocatable). We did **not** create SF devices in the ping phases. |
| **Milestone 2 / early Phase 3** — SF claimed by a DPU pod (`ping-sf` DPUService, or early Multus `ping-dpu`) + NAD `mybrsfc-lab` | Took one SF from the pool, attached it to **Bridge `br-sfc`**, and gave the pod **Interface `net1`**. Example early session: **`en3f0pf0sf16`** with OVS `dpf-id=…/net1`. |

So: **we did not “create” that SF as a new hardware port.**  
We **claimed and plugged** an already-provisioned SF when the DPU pod started.

(HBN had already claimed another SF earlier — `en3f0pf0sf17` — when the HBN DPUService came up.)

#### General pipeline (same mechanism)

| Step | Who | What |
|---|---|---|
| 1. SF devices on the card | BlueField / mlx5 + DPF provisioning / flavor | Netdevs `en3f0pf0sfN` exist |
| 2. Advertise to Kubernetes | DPF device plugin | `nvidia.com/bf_sf` allocatable |
| 3. Assign to a pod | Scheduler + device plugin (`bf_sf: "1"`) | `ping-sf` (or early `ping-dpu`) |
| 4. Attach to bridge + pod `net1` | Multus + OVS CNI (`mybrsfc-lab`) | Port on `br-sfc` |

Delete the SF-consuming pod → allocation released; the SF netdev usually stays in the pool.

---

## Why does Bridge `br-sfc` exist?

**`br-sfc` is the DPU dataplane hub** — VF representors, SF ports, uplink `p0`, and patches to network functions (e.g. HBN) meet here.

| Question | Answer |
|---|---|
| What is `br-sfc` for? | Shared meeting point for dataplane ports on the DPU |
| Is it only for our ping? | No — ping is one use; HBN and uplink also hang off it |
| Why a link to `br-hbn`? | So the HBN service can reach that same hub |

```text
Bridge br-sfc  ←── patch ──→  Bridge br-hbn
   (hub)                      (HBN only)
```

**Our ping did not use the patch** — only `pf0vf10` and `en3f0pf0sf16` on `br-sfc`.

---

## Why does Bridge `br-comm-ch` exist with one member?

You do **not** need a bridge just to put an IP on one interface.  
DPF/lab still uses **`br-comm-ch`** as the named management channel (mirror of host `br-dpu`): IP stays on the bridge; member today is `pf0vf0`.

---

## Management vs ping (short)

**Management (purple):**  
`br-dpu` (`eno12399np0` + `enp13s0f0v0`) —PCIe VF0— `pf0vf0` → `br-comm-ch` (`172.22.222.8`)

**Ping (orange):**  
`ping-host` → `enp13s0f0v10` —PCIe VF10— `pf0vf10` → **`br-sfc`** → SF → `ping-sf`
