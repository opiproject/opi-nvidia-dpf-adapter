# User guide — Milestone 3: Create (OPI → DPF Ready)

After [Milestone 1](user-guide-milestone-01-dpf-bringup.md) and
[Milestone 2](user-guide-milestone-02-observe.md), run **Create** on BlueField-**3**:
OPI `DataProcessingUnit` → adapter-owned DPF children → DPF `phase=Ready` →
OPI `DPFReady=True`.

Lab default is a **Kamaji-backed `DPUCluster`**. Full lab log / paste space:
`working-directory/GOAL-03-create-dpu.md`.

---

## Pass criteria

| Check | Want |
|---|---|
| Kamaji | CRD + `kamaji-system` pods Ready |
| `DPUCluster` | `type=kamaji`, Ready (`dpucluster-kamaji-lab.yaml`) |
| DPF `DPU` | `phase=Ready` |
| OPI | `DPFReady=True` / `AllChildrenReady`, `DPFHardwareCompatible=True` |
| `OPERATIONAL` | **Not** required (dataplane / L2) |

---

## Prerequisites

- M1: `VendorOperatorSupported` / `VendorOperatorReady`; hardware VSP; `kamaji-cm` up
- M2: Observe / correlation concepts (BF-3 may overlap Create)
- **`make lab-kamaji`** before applying the Kamaji `DPUCluster`
- **`clusterEndpoint.keepalived`** on the `DPUCluster` (NVIDIA path: VIP on OOB).
  Do **not** set k3s `service-node-port-range=6443-…` — that broke host kubectl before.
- `br-dpu` / OOB as required for provisioning
- If a static `DPUCluster` is still live: follow **Static → Kamaji cutover** in M1

---

## Procedure (short)

```bash
# 0) Confirm we are NOT using the NodePort-6443 k3s hack
sudo grep -n 'service-node-port-range' /etc/rancher/k3s/config.yaml || echo "ok"

# 1) Kamaji + manager enabled
make lab-kamaji
kubectl -n dpf-operator-system patch dpfoperatorconfig dpfoperatorconfig --type merge \
  -p '{"spec":{"kamajiClusterManager":{"disable":false},"staticClusterManager":{"disable":true}}}'

# 2) dh5 sample: keepalived br-dpu + vip 172.22.1.200 (sync tree, then apply)
kubectl apply -f config/samples/dpucluster-kamaji-lab.yaml
kubectl -n dpf-operator-system get dpucluster dpu-cluster-1 -w

# 3) Create
kubectl apply -f config/samples/dataprocessingunit-bf3-lab.yaml
kubectl -n dpf-operator-system get dpu,bfb -o wide -w

# 4) PASS
kubectl get dataprocessingunit dh5-bluefield-3 \
  -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.reason}{"\n"}{end}'
```

Join targets the **Kamaji VIP**, not host k3s NodePort. Keep
`make lab-k3s-join-surface` for host/Argo tooling only.

---

## Related

| Doc | Role |
|---|---|
| [user-guide-milestone-01-dpf-bringup.md](user-guide-milestone-01-dpf-bringup.md) | Bring-up + Kamaji install + cutover |
| [user-guide-milestone-02-observe.md](user-guide-milestone-02-observe.md) | Observe / Read |
| [lcm-preflight-deps.md](lcm-preflight-deps.md) | Kamaji conditional Blocked |
| `working-directory/GOAL-03-create-dpu.md` | Lab runbook + results |
