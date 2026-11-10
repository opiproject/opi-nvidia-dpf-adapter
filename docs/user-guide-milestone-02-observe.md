# User guide — Milestone 2: Observe (Read before Create)

After [Milestone 1](user-guide-milestone-01-dpf-bringup.md) has installed
`dpf-operator` via OPI LCM, prove **observation** before any OPI→DPF Create.

This milestone applies an OPI `DataProcessingUnit`, lets the VSP stamp
hardware identity, projects status onto that object, and reads existing
DPF inventory. It does **not** server-side-apply `DPUDevice` / `DPUFlavor` /
`BFB` / `DPU`.

Create emit is **Milestone 3**.

---

## Pass criteria

| Check | Want |
|---|---|
| OPI `DataProcessingUnit` | Exists; product name matches the card; `nodeName` matches the host |
| VSP annotations | Serial, PCI, `discovery.opiproject.org/product-name` |
| `Ready` | True when hardware healthy |
| `DPFHardwareCompatible` / `DPFReady` | Present; honest reasons (BF2 ≠ BF3 Create profile) |
| DPF inventory | Readable and correlated to OPI |
| Create | No new adapter-emitted DPF children |

---

## Why Observe first

- Create mutates DPF provisioning and can re-trigger NVCONFIG / host reset.
- Status writers are separate from emit (`DPFReady`, `DPFHardwareCompatible`).
- Current FieldMapping emit gates require **BlueField-3**. A BlueField-2 lab
  card is observe-only by design until an explicit Create profile lands.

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

Or: `DPU_PROFILE=bf3 ./goal02-observe.sh` from `working-directory/`.

### 4) Confirm VSP + status

```bash
# BF-3 example:
kubectl get dataprocessingunit dh5-bluefield-3 -o yaml
kubectl get dataprocessingunit dh5-bluefield-3 \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status}/{.reason}{"\n"}{end}'
```

On **BlueField-2**, expect `DPFHardwareCompatible=False` / `UnsupportedHardware`
(Create profile is BF-3). On **BlueField-3** with matching VSP stamps, Create
emit may start (Goal-03 overlap) — still verify annotations/conditions first.

### 5) Confirm no Create

```bash
kubectl -n dpf-operator-system get dpu,dpudevice,dpuflavor,bfb -o wide
# Compare to step 2 — no new adapter-owned children for this OPI DPU
```

### 6) Correlate

Match OPI annotations (serial / PCI / node) to any existing DPF `DPU` objects.
Absence of a live DPF DPU after prior lab churn still allows Observe PASS if
VSP + status gates hold and no Create occurred.

---

## Minimal command map

| Step | Action |
|---|---|
| 1 | Verify Milestone 1 Vendor* + hardware VSP |
| 2 | `kubectl get` DPF inventory |
| 3 | Apply `dataprocessingunit-bf2-lab.yaml` |
| 4 | Check annotations + conditions |
| 5 | Confirm zero Create emit |
| 6 | Correlate OPI ↔ DPF |

---

## Related

| Doc | Role |
|---|---|
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | M1 operator bring-up |
| [vsp.md](vsp.md) | VSP / annotations |
| [mapping-spec.md](mapping-spec.md) | Emit + status FieldMapping |
| [hybrid-integration-design.md](hybrid-integration-design.md) | Status ownership table |
