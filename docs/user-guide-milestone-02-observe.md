# User guide — Milestone 2: Observe (Read before Create)

After [Milestone 1](user-guide-milestone-01-dpf-bringup.md) has installed
`dpf-operator` via OPI LCM, prove **observation**: apply an OPI
`DataProcessingUnit`, let the VSP stamp hardware identity, project status,
and read DPF inventory.

Create emit is **Milestone 3**. On **BlueField-3** labs the mapping `when:`
gate matches the card, so Observe can **overlap** Create — that is expected.
On **BlueField-2**, emit stays gated off (observe-only).

---

## Pass criteria

### BlueField-2 (`dh2`) — strict Observe

| Check | Want |
|---|---|
| OPI `DataProcessingUnit` | Exists; `BlueField-2`; `nodeName` matches host |
| VSP annotations | Serial, PCI, `discovery.opiproject.org/product-name` ≈ BlueField-2 |
| `Ready` | True when hardware healthy |
| `DPFHardwareCompatible` | `False` / `UnsupportedHardware` |
| `DPFReady` | Not Create success (`AllChildrenReady`) |
| Create | **No** new adapter-emitted DPF children |

### BlueField-3 (`dh5`) — Observe + correlation (Create may already exist)

| Check | Want |
|---|---|
| OPI `DataProcessingUnit` | Exists; `BlueField-3`; `nodeName=dh5` |
| VSP annotations | Serial, PCI, product-name ≈ BlueField-3 |
| `DPFHardwareCompatible` | `True` / supported generation |
| `DPFReady` | `True` / `AllChildrenReady` once DPF `DPU` phase=`Ready` |
| DPF inventory | Readable; OPI labels/ownerRefs correlate to DPF `DPU`/`BFB`/… |
| `OPERATIONAL` on DPF DPU | **Not** a Milestone-2 gate (runtime/dataplane; see M1 troubleshooting) |

---

## Why Observe first

- Create mutates DPF provisioning and can re-trigger NVCONFIG / host reset.
- Status writers are separate from emit (`DPFReady`, `DPFHardwareCompatible`).
- FieldMapping emit gates require **BlueField-3**. BF-2 is observe-only until
  an explicit Create profile lands.

---

## Procedure

### 1) Baseline (Milestone 1 still healthy)

```bash
kubectl get dpuoperatorconfig dpu-operator-config -o yaml | sed -n '/status:/,$p'
kubectl get pods -n opi-nvidia-dpf-adapter-system
# Want: Vendor* True; hardware VSP 1/1
```

### 2) Read DPF inventory

```bash
kubectl -n dpf-operator-system get dpu,dpudevice,dpuflavor,bfb -o wide
```

Save this as the “before” snapshot.

### 3) Apply OPI DataProcessingUnit (lab sample)

```bash
# BlueField-3 lab (dh5):
kubectl apply -f config/samples/dataprocessingunit-bf3-lab.yaml
# BlueField-2 lab (dh2, Observe-only):
# kubectl apply -f config/samples/dataprocessingunit-bf2-lab.yaml
```

Or from `working-directory/`:

```bash
ADAPTER_DIR=~/opi-nvidia-dpf-adapter ./goal02-observe.sh          # dh5 → bf3
DPU_PROFILE=bf2 ADAPTER_DIR=~/opi-nvidia-dpf-adapter ./goal02-observe.sh
```

### 4) Confirm VSP + status

```bash
kubectl get dataprocessingunit dh5-bluefield-3 -o yaml   # or dh2-bluefield-2
kubectl get dataprocessingunit <name> \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status}/{.reason}{"\n"}{end}'
```

### 5) Create check (profile-specific)

**BF-2:** inventory must match step 2 for adapter-owned children (no emit).

**BF-3:** owned children are allowed. Confirm correlation:

```bash
kubectl -n dpf-operator-system get dpu,dpudevice,dpuflavor,bfb -o wide
kubectl get dpu,dpudevice,dpuflavor,bfb -A \
  -l translation.opi.nvidia.com/source-name=dh5-bluefield-3 -o wide
```

### 6) Correlate

Match OPI annotations (serial / PCI / node) to DPF `DPU` objects.

---

## Minimal command map

| Step | BF-2 (`dh2`) | BF-3 (`dh5`) |
|---|---|---|
| 1 | Vendor* + VSP | Same |
| 2 | DPF inventory | Same |
| 3 | `dataprocessingunit-bf2-lab.yaml` | `dataprocessingunit-bf3-lab.yaml` |
| 4 | Annotations + BF2 status reasons | Annotations + `DPFReady`/`Compatible` |
| 5 | Zero Create emit | Correlate owned children |
| 6 | Correlate | Correlate |

---

## Related

| Doc | Role |
|---|---|
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | M1 operator bring-up |
| [user-guide-milestone-03-create.md](user-guide-milestone-03-create.md) | M3 Create / Kamaji DPUCluster |
| [vsp.md](vsp.md) | VSP / annotations |
| [mapping-spec.md](mapping-spec.md) | Emit + status FieldMapping |
| [hybrid-integration-design.md](hybrid-integration-design.md) | Status ownership table |
