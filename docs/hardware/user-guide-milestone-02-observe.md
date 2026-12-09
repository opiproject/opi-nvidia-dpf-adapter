# User guide — Milestone 2: Observe (before Create)

> **Historical reference.** Fresh lab: [user-guide-milestones.md](../user-guide-milestones.md).
> Do **not** hand-apply `dataprocessingunit-bf3-hardware.yaml` when `dpu-daemon`
> owns the host CR (daemon deletes competing host CRs for the node).

**Order (historical):** complete [Milestone 1](user-guide-milestone-01-dpf-bringup.md) first.
Do **not** start [Milestone 3](user-guide-milestone-03-create.md) until this
guide’s PASS checks are green.

**Goal:** prove the adapter can **see** the BlueField (VSP annotations +
status) and that you can **read** DPF inventory — without treating Create /
`phase=Ready` / `OPERATIONAL` as this milestone’s gate.

Full lab paste log: `working-directory/GOAL-02-observe-dpu.md`.

---

## Pass criteria

### BlueField-2 (`dh2`) — Observe only

| Check | Want |
|---|---|
| OPI `DataProcessingUnit` | Exists; `BlueField-2`; `nodeName` = host |
| VSP annotations | Serial, PCI, `discovery.opiproject.org/product-name` ≈ BlueField-2 |
| `DPFHardwareCompatible` | `False` / `UnsupportedHardware` |
| Adapter Create emit | **No** new owned DPF `DPU`/`BFB`/`DPUDevice` (BF-2 gated off) |

### BlueField-3 (`dh5`) — Observe (Create is Milestone 3)

| Check | Want |
|---|---|
| OPI `DataProcessingUnit` | Exists; `BlueField-3`; `nodeName=dh5` |
| VSP annotations | Serial, PCI, product-name ≈ BlueField-3 |
| `DPFHardwareCompatible` | `True` / supported generation |
| Inventory readable | `kubectl -n dpf-operator-system get dpu,dpudevice,dpuflavor,bfb` |
| Correlation | Labels `translation.opi.nvidia.com/source-name=<opi-name>` if children exist |

**Out of scope for M2:** DPF `phase=Ready`, `OPERATIONAL=True`, Kamaji join,
OVS-DOCA. Those are Milestone 3.

On BF-3 the FieldMapping `when:` gate matches the card, so applying the lab
DPU **may** start Create emit. That overlap is OK — still finish M2 PASS
(VSP + inventory) before you chase Ready in M3.

---

## Procedure

### Step 1 — Confirm Milestone 1 still healthy

```bash
kubectl get dpuoperatorconfig dpu-operator-config \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
kubectl get pods -n opi-nvidia-dpf-adapter-system
# Want: VendorOperatorSupported/Ready True; hardware VSP 1/1
```

**Manual / customization after this step:** none.

---

### Step 2 — Snapshot DPF inventory (“before”)

```bash
kubectl -n dpf-operator-system get dpu,dpudevice,dpuflavor,bfb -o wide
```

Save the output. BF-2 must not grow adapter-owned Create children after step 3.

**Manual / customization after this step:** none.

---

### Step 3 — Apply OPI `DataProcessingUnit` (Observe sample)

```bash
cd ~/opi-nvidia-dpf-adapter   # or your sync path

# BlueField-2 (Observe-only):
kubectl apply -f config/samples/dataprocessingunit-bf2-hardware.yaml

# BlueField-3 (Observe; Create may start — finish M2 checks, then go to M3):
# Prefer applying the DPU *without* waiting on Ready here.
kubectl apply -f config/samples/dataprocessingunit-bf3-hardware.yaml
```

Or:

```bash
ADAPTER_DIR=~/opi-nvidia-dpf-adapter ./goal02-observe.sh          # dh5 → bf3
DPU_PROFILE=bf2 ADAPTER_DIR=~/opi-nvidia-dpf-adapter ./goal02-observe.sh
```

**Manual / customization after this step:**

| Lab | Customization |
|---|---|
| Host name ≠ `dh5` / `dh2` | Edit `spec.nodeName` in the sample to match `kubectl get nodes` |
| Product string | Must match VSP `discovery.opiproject.org/product-name` |
| BF-3 Create timing | Do **not** apply `dpuflavor-bf3-hardware.yaml` or expect `OPERATIONAL` yet — that is M3 |

---

### Step 4 — Confirm VSP annotations + status

```bash
NAME=dh5-bluefield-3   # or dh2-bluefield-2
kubectl get dataprocessingunit "$NAME" -o yaml | \
  egrep -i 'product|serial|pci|nodeName|annotations:' -A2 | head -40
kubectl get dataprocessingunit "$NAME" \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
```

**Manual / customization after this step:** if annotations are empty, check VSP
pod logs (`opi-nvidia-dpf-adapter-system`, component=vsp) and that
`spec.nodeName` matches the node the VSP DaemonSet runs on. See Appendix.

---

### Step 5 — Correlate OPI ↔ DPF (and Create-emit check)

```bash
NAME=dh5-bluefield-3
kubectl -n dpf-operator-system get dpu,dpudevice,dpuflavor,bfb -o wide
kubectl get dpu,dpudevice,dpuflavor,bfb -A \
  -l translation.opi.nvidia.com/source-name="$NAME" -o wide
```

| Profile | Expect |
|---|---|
| BF-2 | Same inventory as step 2 for adapter-owned Create children |
| BF-3 | Owned children may appear; correlate serial/PCI/node — **do not** block M2 on `phase=Ready` |

**Manual / customization after this step:** none for M2 PASS.

---

### Step 6 — Milestone 2 PASS → go to Milestone 3

When step 4–5 match the Pass criteria table, continue to
[Milestone 3 — Create](user-guide-milestone-03-create.md).

---

## Appendix — Troubleshooting (Observe)

### VSP never stamps product / serial

```bash
kubectl -n opi-nvidia-dpf-adapter-system get pods -l app.kubernetes.io/component=vsp -o wide
kubectl -n opi-nvidia-dpf-adapter-system logs -l app.kubernetes.io/component=vsp --tail=80
kubectl get nodefeaturerule opi-nvidia-bluefield-profile
lspci -nn -d 15b3: | head
```

Confirm lab deploy profile (hardware VSP, not kind mock) and `spec.nodeName`.

### BF-2 unexpectedly emitting DPF Create children

Product/when gate should block BF-2. Confirm
`discovery.opiproject.org/product-name` is BlueField-2 and mapping when-clauses
were not locally edited.

### BF-3 already provisioning while still on M2

Expected overlap. Record VSP + correlation for M2 PASS, then follow M3 for
Kamaji, flavor, Ready, OPERATIONAL.

---

## Related

| Doc | Role |
|---|---|
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | M1 bring-up |
| [user-guide-milestone-03-create.md](user-guide-milestone-03-create.md) | M3 Create (**next**) |
| [vsp.md](../vsp.md) | VSP / annotations |
| [mapping-spec.md](../mapping-spec.md) | FieldMapping |
| `working-directory/GOAL-02-observe-dpu.md` | Lab paste log |
