#!/usr/bin/env bash
# Spike: answer the six data-plane questions the NVIDIA parity plan depends on.
#
#   S1  Who creates the host VFs, and which VFs does DPF already use?
#   S2  How does a host node map to its DPU node in the Kamaji tenant cluster?
#   S3  Can one DPUServiceChain port select several VF interfaces, and do VFs
#       in one switch get L2 connectivity?
#   S4  How long does a vf-type DPUServiceInterface take to become Ready?
#   S5  What happens to traffic when a chain is swapped, and may one interface
#       sit in two chains?
#   S6  Can the upstream dpu-cni / device-plugin path work with these mlx5 VFs?
#
# Read-only by default (S1, S2 and the static half of S6).
#
# ACTIVE=1 additionally runs S3-S5 and the PF-side half of S6. It temporarily:
#   - toggles VF attributes through the PF (MAC/VLAN/spoofchk/trust), then
#     restores the original MAC
#   - moves two spare host VFs into throwaway netns spike-a / spike-b and
#     pings between them
#   - applies two vf DPUServiceInterfaces and up to two DPUServiceChains in
#     SPIKE_NS, labelled spike.opiproject.org/run=<stamp>
# Everything ACTIVE creates is removed on exit, including on failure or Ctrl-C.
# It never writes sriov_numvfs and never uses VF0.
#
# Run this on the x86 machine the BlueField is plugged into, as root, with the
# DPU provisioned and OPERATIONAL:
#   bash ./scripts/debug/spike-nvidia-dataplane.sh
#   ACTIVE=1 bash ./scripts/debug/spike-nvidia-dataplane.sh
#   ACTIVE=1 DPU_IP=<bluefield-ssh-ip> DPU_USER=ubuntu DPU_PASS=<pw> \
#     bash ./scripts/debug/spike-nvidia-dataplane.sh
#   make debug-spike-dataplane ACTIVE=1
#
# DPU_IP is the BlueField address to SSH to (its OOB or internal IP).
# DPU_USER and DPU_PASS are that SSH login, and DPU_PASS is also the sudo
# password for ovs-vsctl on the BlueField. They are not the x86 machine's
# credentials. Leave DPU_IP unset and they are ignored: br-sfc ports, flows,
# and OVS timings are skipped, and everything else still runs. DPU_USER
# defaults to ubuntu. With key-based SSH and passwordless sudo, DPU_PASS
# can stay unset.
#
# Output: OUT_DIR (default /tmp/spike-nvidia-dataplane-<stamp>) and OUT_DIR.tgz.
# It contains serials and addresses. Share it privately; do not commit it.
set -uo pipefail

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT_DIR="${OUT_DIR:-/tmp/spike-nvidia-dataplane-${STAMP}}"
KUBECTL="${KUBECTL:-kubectl}"
DPU_CLUSTER="${DPU_CLUSTER:-dpu-cluster-1}"
DPF_NS="${DPF_NS:-dpf-operator-system}"
OPI_NS="${OPI_NS:-openshift-dpu-operator}"
SPIKE_NS="${SPIKE_NS:-default}"
TENANT_KC="${TENANT_KUBECONFIG:-/tmp/dpu-cluster.kubeconfig}"
HOST_NODE="${HOST_NODE:-$(hostname)}"
ACTIVE="${ACTIVE:-0}"
PF_PCI="${PF_PCI:-}"
VF_A="${VF_A:-}"
VF_B="${VF_B:-}"
SPIKE_IP_A="${SPIKE_IP_A:-10.199.77.1/24}"
SPIKE_IP_B="${SPIKE_IP_B:-10.199.77.2/24}"
READY_TIMEOUT_S="${READY_TIMEOUT_S:-300}"
DPU_USER="${DPU_USER:-ubuntu}"
SUMMARY="${OUT_DIR}/SUMMARY.txt"

IFC_RES="dpuserviceinterfaces.svc.dpu.nvidia.com"
CHAIN_RES="dpuservicechains.svc.dpu.nvidia.com"

CREATED_OBJS=()
PING_PID=""
CLEANED=0
WORKING_MODE=""

mkdir -p "${OUT_DIR}"
: > "${SUMMARY}"
exec 3>&1

hk() { "${KUBECTL}" "$@"; }
tk() { "${KUBECTL}" --kubeconfig="${TENANT_KC}" "$@"; }
note() { printf '%s\n' "$*" >> "${SUMMARY}"; printf '%s\n' "$*" >&3; }
hdr() { printf '\n===== %s =====\n' "$*"; }
cmd() {
  printf '\n$ %s\n' "$*"
  "$@" 2>&1
  local rc=$?
  [[ ${rc} -eq 0 ]] || printf '(exit %d)\n' "${rc}"
  return 0
}
now() { date +%s.%3N; }
elapsed() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f", b - a }'; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }
}

# ---------------------------------------------------------------- DPU access

if [[ -n "${DPU_PASS:-}" ]]; then
  SUDO="echo '${DPU_PASS}' | sudo -S -p ''"
else
  SUDO="sudo -n"
fi

dpu_sh() {
  [[ -n "${DPU_IP:-}" ]] || return 99
  local opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
    -o ConnectTimeout=10 -o LogLevel=ERROR)
  if [[ -n "${DPU_PASS:-}" ]]; then
    command -v sshpass >/dev/null 2>&1 || { echo "sshpass missing"; return 98; }
    sshpass -p "${DPU_PASS}" ssh "${opts[@]}" "${DPU_USER}@${DPU_IP}" "$*"
  else
    ssh "${opts[@]}" "${DPU_USER}@${DPU_IP}" "$*"
  fi
}

ovs_snap() {
  {
    hdr "OVS br-sfc: $1 @ $(date -u +%T)"
    if ! dpu_sh "${SUDO} ovs-vsctl get bridge br-sfc fail_mode; \
        echo '--- ports'; ${SUDO} ovs-vsctl list-ports br-sfc; \
        echo '--- flows'; ${SUDO} ovs-ofctl -O OpenFlow13 dump-flows br-sfc 2>/dev/null \
          || ${SUDO} ovs-ofctl dump-flows br-sfc"; then
      echo "(no DPU access: set DPU_IP / DPU_USER [/ DPU_PASS] to capture OVS)"
    fi
  } >> "${OUT_DIR}/ovs-snapshots.txt" 2>&1
}

ovs_has_port() {
  dpu_sh "${SUDO} ovs-vsctl list-ports br-sfc" 2>/dev/null | grep -qx "$1"
}

# ---------------------------------------------------------------- PCI / VFs

bf_pfs() {
  local d
  for d in /sys/bus/pci/devices/*; do
    [[ "$(cat "${d}/vendor" 2>/dev/null)" == "0x15b3" ]] || continue
    [[ -r "${d}/sriov_totalvfs" ]] || continue
    [[ "$(cat "${d}/sriov_totalvfs" 2>/dev/null || echo 0)" -gt 0 ]] || continue
    basename "${d}"
  done
}

netdev_of() { ls "/sys/bus/pci/devices/$1/net" 2>/dev/null | head -n1; }

# Prints "idx vf-pci netdev driver master" for every VF of a PF.
vf_rows() {
  local pf="$1" l idx vpci nd drv master
  for l in /sys/bus/pci/devices/"${pf}"/virtfn*; do
    [[ -e "${l}" ]] || continue
    idx="${l##*virtfn}"
    vpci="$(basename "$(readlink -f "${l}")")"
    nd="$(netdev_of "${vpci}")"
    drv="none"
    [[ -e "/sys/bus/pci/devices/${vpci}/driver" ]] &&
      drv="$(basename "$(readlink -f "/sys/bus/pci/devices/${vpci}/driver")")"
    master="-"
    if [[ -n "${nd}" ]]; then
      master="$(ip -o link show dev "${nd}" 2>/dev/null | grep -o 'master [^ ]*' | awk '{print $2}')"
      master="${master:--}"
    fi
    printf '%s %s %s %s %s\n' "${idx}" "${vpci}" "${nd:-<not-in-host-netns>}" "${drv}" "${master}"
  done | sort -n
}

vf_netdev() { vf_rows "${PF_PCI}" | awk -v i="$1" '$1 == i { print $3 }'; }

vf_admin_mac() {
  ip link show "$1" | awk -v v="vf $2" '
    $0 ~ "^ *" v " " { for (i = 1; i <= NF; i++) if ($i == "link/ether") { print $(i + 1); exit } }'
}

# ---------------------------------------------------------------- S1

s1() {
  local f="${OUT_DIR}/s1-vf-ownership.txt" pf nd p mst
  {
    hdr "S1: who creates host VFs, which ones DPF uses"
    cmd lspci -nn -d 15b3:
    for pf in $(bf_pfs); do
      nd="$(netdev_of "${pf}")"
      hdr "PF ${pf} netdev=${nd:-?}"
      for k in device sriov_totalvfs sriov_numvfs sriov_drivers_autoprobe numa_node; do
        printf '%-24s %s\n' "${k}" "$(cat "/sys/bus/pci/devices/${pf}/${k}" 2>/dev/null)"
      done
      [[ -n "${nd}" ]] && cmd ethtool -i "${nd}"
      cmd devlink dev eswitch show "pci/${pf}"
      [[ -n "${nd}" ]] && cmd ip -d link show "${nd}"
      printf '\nidx vf-pci netdev driver master\n'
      vf_rows "${pf}"
    done

    hdr "host bridges"
    cmd bridge link show

    hdr "kernel log: SR-IOV enable events"
    journalctl -k -o short-iso --no-pager 2>/dev/null |
      grep -iE 'sr-?iov|num_?vfs|enabl.*vf' | tail -n 60

    hdr "files that could set sriov_numvfs at boot"
    grep -rIl 'sriov_numvfs' /etc /lib/udev /usr/lib/udev /usr/local/bin /usr/local/sbin 2>/dev/null | head -n 40
    cmd systemctl list-units --all --no-pager --plain 'sriov*' 'mlnx*' 'rshim*' 'dpf*' 'openibd*'

    hdr "DPUFlavor nvconfig"
    cmd hk get dpuflavor -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\t"}{.spec.nvconfig}{"\n"}{end}'

    hdr "DPF DPU -> flavor"
    cmd hk get dpu -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,FLAVOR:.spec.dpuFlavor,PHASE:.status.phase'

    hdr "pods requesting VF resources"
    hk get pods -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,NODE:.spec.nodeName,MLNX:.spec.containers[*].resources.requests.nvidia\.com/mlnx_sriov,OPI:.spec.containers[*].resources.requests.openshift\.io/dpu' 2>&1 |
      awk 'NR == 1 || $4 != "<none>" || $5 != "<none>"'

    hdr "DPF pods on ${HOST_NODE}: log lines about VFs"
    for p in $(hk -n "${DPF_NS}" get pods --field-selector "spec.nodeName=${HOST_NODE}" -o name 2>/dev/null); do
      echo "--- ${p}"
      hk -n "${DPF_NS}" logs "${p}" --all-containers --tail=5000 2>/dev/null |
        grep -iE 'sriov|numvfs|num_of_vfs|virtual function|[^a-z]vfs?[^a-z]' | tail -n 30
    done

    mst="$(command -v mstconfig || command -v mlxconfig || true)"
    if [[ -n "${mst}" ]]; then
      for pf in $(bf_pfs); do
        hdr "firmware config ${pf}"
        "${mst}" -d "${pf}" q NUM_OF_VFS SRIOV_EN NUM_VF_MSIX 2>&1 | tail -n 8
      done
    else
      hdr "firmware config: mstconfig/mlxconfig not installed (skipped)"
    fi
  } > "${f}" 2>&1

  for pf in $(bf_pfs); do
    nd="$(netdev_of "${pf}")"
    note "S1 PF ${pf} (${nd:-?}): totalvfs=$(cat "/sys/bus/pci/devices/${pf}/sriov_totalvfs") numvfs=$(cat "/sys/bus/pci/devices/${pf}/sriov_numvfs")"
    note "S1   VF0 master: $(vf_rows "${pf}" | awk '$1 == 0 { print $5 }'); VFs not in host netns: $(vf_rows "${pf}" | awk '$3 == "<not-in-host-netns>" { printf "%s ", $1 }')"
    note "S1   VFs on a bridge: $(vf_rows "${pf}" | awk '$5 != "-" { printf "%s(%s) ", $1, $5 }')"
  done
  note "S1 DPUFlavor NUM_OF_VFS: $(hk get dpuflavor -A -o jsonpath='{.items[*].spec.nvconfig}' 2>/dev/null | grep -oE 'NUM_OF_VFS=[0-9]+' | sort -u | tr '\n' ' ')"
  note "S1 boot files mentioning sriov_numvfs: $(grep -rIl 'sriov_numvfs' /etc /lib/udev /usr/lib/udev /usr/local/bin /usr/local/sbin 2>/dev/null | wc -l)"
}

# ---------------------------------------------------------------- S2

s2() {
  local f="${OUT_DIR}/s2-node-mapping.txt" r
  {
    hdr "S2: host node <-> DPU node mapping"
    cmd hk get nodes -o wide --show-labels
    cmd hk get dpu -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,DPUNODE:.spec.dpuNodeName,PHASE:.status.phase,PCI:.spec.pciAddress'
    cmd hk get dpu -A -o yaml
    cmd hk get dpunodes.provisioning.dpu.nvidia.com -A -o yaml
    cmd hk get dpudevice -A -o yaml
    cmd hk get dpucluster -A -o yaml
    hdr "existing host-side DPF service objects"
    cmd hk get "${IFC_RES}" -A -o yaml
    cmd hk get "${CHAIN_RES}" -A -o yaml
    if tk get nodes >/dev/null 2>&1; then
      hdr "tenant cluster"
      cmd tk get nodes -o wide --show-labels
      cmd tk get nodes -o yaml
      cmd tk api-resources --api-group=svc.dpu.nvidia.com
      for r in serviceinterfacesets serviceinterfaces servicechainsets servicechains; do
        cmd tk get "${r}.svc.dpu.nvidia.com" -A -o yaml
      done
    else
      echo "tenant kubeconfig unavailable (${TENANT_KC})"
    fi
  } > "${f}" 2>&1

  note "S2 DPF DPU (name / dpuNodeName / phase):"
  hk get dpu -A -o custom-columns='NAME:.metadata.name,DPUNODE:.spec.dpuNodeName,PHASE:.status.phase' --no-headers 2>&1 |
    sed 's/^/S2   /' | tee -a "${SUMMARY}" >&3
  if tk get nodes >/dev/null 2>&1; then
    note "S2 tenant nodes and their dpu/nvidia labels:"
    tk get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.labels}{"\n"}{end}' 2>/dev/null |
      while IFS=$'\t' read -r n labels; do
        printf 'S2   %s: %s\n' "${n}" "$(printf '%s' "${labels}" | tr -d '{}' | tr ',' '\n' | grep -iE 'dpu|nvidia|provisioning|hostname' | tr '\n' ' ')"
      done | tee -a "${SUMMARY}" >&3
  else
    note "S2 tenant kubeconfig unavailable"
  fi
}

# ---------------------------------------------------------------- S6 static

s6_static() {
  local f="${OUT_DIR}/s6-opi-cni-static.txt" d found=""
  {
    hdr "S6 static: OPI CNI / device-plugin prerequisites on ${HOST_NODE}"
    for d in /etc/cni/net.d /var/lib/rancher/k3s/agent/etc/cni/net.d /opt/cni/bin \
        /var/lib/rancher/k3s/data/current/bin /var/lib/rancher/k3s/data/cni; do
      echo "--- ${d}"
      ls -la "${d}" 2>&1 | head -n 60
    done
    hdr "kubelet device-plugin sockets"
    cmd ls -la /var/lib/kubelet/device-plugins
    hdr "OPI operator objects"
    cmd hk get dpuoperatorconfig -o yaml
    cmd hk -n "${OPI_NS}" get ds -o wide
    cmd hk -n "${OPI_NS}" get ds dpu-daemon -o jsonpath='{.spec.template.spec.nodeSelector}'
    cmd hk get node "${HOST_NODE}" --show-labels
    cmd hk get dataprocessingunits -o yaml
    hdr "NADs"
    cmd hk get network-attachment-definitions.k8s.cni.cncf.io -A
    cmd hk -n default get network-attachment-definitions.k8s.cni.cncf.io default-sriov-net -o yaml
    cmd hk get pods -A -o wide --field-selector "spec.nodeName=${HOST_NODE}"
  } > "${f}" 2>&1

  for d in /opt/cni/bin /var/lib/rancher/k3s/data/current/bin /var/lib/rancher/k3s/data/cni /var/lib/cni/bin; do
    [[ -x "${d}/dpu-cni" ]] && found+="${d}/dpu-cni "
  done
  note "S6 dpu-cni binary on host: ${found:-not found}"
  note "S6 dpu-daemon nodeSelector: $(hk -n "${OPI_NS}" get ds dpu-daemon -o jsonpath='{.spec.template.spec.nodeSelector}' 2>/dev/null || echo '?'); node ${HOST_NODE} label dpu=$(hk get node "${HOST_NODE}" -o jsonpath='{.metadata.labels.dpu}' 2>/dev/null)"
  note "S6 node allocatable openshift.io/dpu=$(hk get node "${HOST_NODE}" -o jsonpath='{.status.allocatable.openshift\.io/dpu}' 2>/dev/null) nvidia.com/mlnx_sriov=$(hk get node "${HOST_NODE}" -o jsonpath='{.status.allocatable.nvidia\.com/mlnx_sriov}' 2>/dev/null)"
}

# ---------------------------------------------------------------- S6 active

S6_ORIG_MAC=""
S6_PF_ND=""

try_op() {
  local name="$1" out rc
  shift
  out="$("$@" 2>&1)"
  rc=$?
  printf '%-14s rc=%d %s\n' "${name}" "${rc}" "${out}"
  if [[ ${rc} -eq 0 ]]; then
    note "S6 PF-side VF op ${name}: OK"
  else
    note "S6 PF-side VF op ${name}: FAIL (${out})"
  fi
}

s6_active() {
  local pfnd="$1" vf="$2" f="${OUT_DIR}/s6-vf-netlink.txt"
  S6_PF_ND="${pfnd}"
  S6_ORIG_MAC="$(vf_admin_mac "${pfnd}" "${vf}")"
  {
    hdr "S6 active: PF-side VF ops the upstream sriov CNI performs (PF ${pfnd}, VF ${vf})"
    echo "original admin MAC: ${S6_ORIG_MAC:-?}"
    try_op mac ip link set "${pfnd}" vf "${vf}" mac 02:00:00:00:5a:01
    try_op vlan0 ip link set "${pfnd}" vf "${vf}" vlan 0
    try_op spoofchk-off ip link set "${pfnd}" vf "${vf}" spoofchk off
    try_op spoofchk-on ip link set "${pfnd}" vf "${vf}" spoofchk on
    try_op trust-on ip link set "${pfnd}" vf "${vf}" trust on
    try_op trust-off ip link set "${pfnd}" vf "${vf}" trust off
    try_op state-auto ip link set "${pfnd}" vf "${vf}" state auto
    try_op max-tx-rate ip link set "${pfnd}" vf "${vf}" max_tx_rate 0
    ip link show "${pfnd}" | grep -E "^ *vf ${vf} "
    s6_restore_mac
  } >> "${f}" 2>&1
}

s6_restore_mac() {
  [[ -n "${S6_PF_ND}" && -n "${S6_ORIG_MAC}" ]] || return 0
  if ip link set "${S6_PF_ND}" vf "${VF_A}" mac "${S6_ORIG_MAC}" 2>&1; then
    echo "restored VF ${VF_A} admin MAC ${S6_ORIG_MAC}"
  else
    echo "could not restore VF ${VF_A} admin MAC ${S6_ORIG_MAC}"
  fi
  S6_ORIG_MAC=""
}

# ---------------------------------------------------------------- ACTIVE helpers

cleanup() {
  [[ ${CLEANED} -eq 1 ]] && return 0
  CLEANED=1
  set +e
  echo "cleanup: removing spike objects and restoring VFs" >&3
  [[ -n "${PING_PID}" ]] && kill "${PING_PID}" 2>/dev/null
  local o ns nd
  for o in "${CREATED_OBJS[@]}"; do
    hk -n "${SPIKE_NS}" delete "${o}" --ignore-not-found --wait=false >/dev/null 2>&1
  done
  for o in "${CREATED_OBJS[@]}"; do
    hk -n "${SPIKE_NS}" wait --for=delete "${o}" --timeout=120s >/dev/null 2>&1
  done
  for ns in spike-a spike-b; do
    ip netns list 2>/dev/null | grep -qw "${ns}" || continue
    nd="$(cat "${OUT_DIR}/.nd-${ns}" 2>/dev/null)"
    if [[ -n "${nd}" ]]; then
      ip -n "${ns}" link set "${nd}" down
      ip -n "${ns}" link set "${nd}" netns 1
    fi
    ip netns del "${ns}"
  done
  s6_restore_mac >> "${OUT_DIR}/s6-vf-netlink.txt" 2>&1
  rm -f "${OUT_DIR}"/.nd-*
  echo "cleanup: done" >&3
}

setup_netns() {
  local ns="$1" idx="$2" addr="$3" nd
  nd="$(vf_netdev "${idx}")"
  [[ -n "${nd}" && "${nd}" != "<not-in-host-netns>" ]] || { echo "VF ${idx} has no host netdev" >&2; return 1; }
  ip netns add "${ns}" || return 1
  echo "${nd}" > "${OUT_DIR}/.nd-${ns}"
  ip link set "${nd}" netns "${ns}" &&
    ip -n "${ns}" link set lo up &&
    ip -n "${ns}" addr add "${addr}" dev "${nd}" &&
    ip -n "${ns}" link set "${nd}" up
}

apply_iface() {
  local name="$1" vf="$2" tag="$3"
  CREATED_OBJS+=("${IFC_RES}/${name}")
  cat <<EOF | hk apply -f - 2>&1
apiVersion: svc.dpu.nvidia.com/v1alpha1
kind: DPUServiceInterface
metadata:
  name: ${name}
  namespace: ${SPIKE_NS}
  labels:
    spike.opiproject.org/run: "${STAMP}"
spec:
  template:
    spec:
      template:
        metadata:
          labels:
            spike-role: host-vf
            spike-vf: "${tag}"
        spec:
          interfaceType: vf
          vf:
            parentInterfaceRef: p0
            pfID: 0
            vfID: ${vf}
EOF
}

# mode=single: one port whose matchLabels select both VFs.
# mode=pair:   two ports, one per VF.
apply_chain() {
  local name="$1" mode="$2" ports
  CREATED_OBJS+=("${CHAIN_RES}/${name}")
  if [[ "${mode}" == "single" ]]; then
    ports='                - serviceInterface:
                    matchLabels:
                      spike-role: host-vf'
  else
    ports='                - serviceInterface:
                    matchLabels:
                      spike-vf: a
                - serviceInterface:
                    matchLabels:
                      spike-vf: b'
  fi
  cat <<EOF | hk apply -f - 2>&1
apiVersion: svc.dpu.nvidia.com/v1alpha1
kind: DPUServiceChain
metadata:
  name: ${name}
  namespace: ${SPIKE_NS}
  labels:
    spike.opiproject.org/run: "${STAMP}"
spec:
  template:
    spec:
      template:
        spec:
          switches:
            - ports:
${ports}
EOF
}

delete_obj() {
  hk -n "${SPIKE_NS}" delete "$1" --ignore-not-found --wait=true --timeout=120s 2>&1
}

conditions_of() {
  hk -n "${SPIKE_NS}" get "$1" \
    -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}' 2>&1
}

# Prints seconds from t0 until Ready=True, or "timeout".
wait_ready() {
  local obj="$1" t0="$2" deadline=$(( SECONDS + READY_TIMEOUT_S )) st
  while (( SECONDS < deadline )); do
    st="$(hk -n "${SPIKE_NS}" get "${obj}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)"
    if [[ "${st}" == "True" ]]; then
      elapsed "${t0}" "$(now)"
      return 0
    fi
    sleep 1
  done
  echo "timeout"
  return 1
}

# Prints seconds from t0 until the representor is on br-sfc, "timeout", or "n/a".
wait_ovs_port() {
  local port="$1" t0="$2" deadline=$(( SECONDS + READY_TIMEOUT_S ))
  if ! dpu_sh true >/dev/null 2>&1; then
    echo "n/a"
    return 0
  fi
  while (( SECONDS < deadline )); do
    if ovs_has_port "${port}"; then
      elapsed "${t0}" "$(now)"
      return 0
    fi
    sleep 1
  done
  echo "timeout"
}

# Prints the number of replies out of 5.
ping_ab() {
  local out
  out="$(ip netns exec spike-a ping -c 5 -W 1 -i 0.3 "${SPIKE_IP_B%/*}" 2>&1)"
  printf '%s\n' "${out}" >> "${OUT_DIR}/s3-pings.txt"
  printf '%s\n' "${out}" | grep -oE '[0-9]+ received' | awk '{print $1}' | grep . || echo 0
}

pick_vfs() {
  local used
  used="$(hk get "${IFC_RES}" -A -o jsonpath='{range .items[*]}{.spec.template.spec.template.spec.vf.vfID}{"\n"}{end}' 2>/dev/null | grep -E '^[0-9]+$' | sort -u)"
  vf_rows "${PF_PCI}" |
    awk '$1 != 0 && $3 != "<not-in-host-netns>" && $5 == "-" { print $1 }' |
    grep -vxF -f <(printf '%s\n' "${used:-__none__}") |
    sort -n | tail -n 2
}

# ---------------------------------------------------------------- S3 + S4

s3_s4() {
  local f="${OUT_DIR}/s3-s4-chain-and-latency.txt" t0 ra rb pa pb rc res mode
  {
    hdr "S3/S4 using VF ${VF_A} (spike-a ${SPIKE_IP_A}) and VF ${VF_B} (spike-b ${SPIKE_IP_B})"
    ovs_snap "baseline"
    note "S3 ping before any spike object: $(ping_ab)/5"

    t0="$(now)"
    apply_iface "spike-pf0vf${VF_A}" "${VF_A}" a
    apply_iface "spike-pf0vf${VF_B}" "${VF_B}" b
    ra="$(wait_ready "${IFC_RES}/spike-pf0vf${VF_A}" "${t0}")"
    rb="$(wait_ready "${IFC_RES}/spike-pf0vf${VF_B}" "${t0}")"
    pa="$(wait_ovs_port "pf0vf${VF_A}" "${t0}")"
    pb="$(wait_ovs_port "pf0vf${VF_B}" "${t0}")"
    note "S4 vf DPUServiceInterface Ready after: A=${ra}s B=${rb}s; representor on br-sfc after: A=${pa} B=${pb}"
    conditions_of "${IFC_RES}/spike-pf0vf${VF_A}"
    cmd tk get serviceinterfaces.svc.dpu.nvidia.com -A -o yaml
    ovs_snap "after interfaces"
    note "S3 ping with interfaces but no chain: $(ping_ab)/5"

    for mode in single pair; do
      t0="$(now)"
      apply_chain spike-chain-1 "${mode}"
      rc="$(wait_ready "${CHAIN_RES}/spike-chain-1" "${t0}")"
      sleep 5
      conditions_of "${CHAIN_RES}/spike-chain-1"
      cmd tk get servicechains.svc.dpu.nvidia.com -A -o yaml
      ovs_snap "chain-1 mode=${mode}"
      res="$(ping_ab)"
      note "S3 chain mode=${mode} ($([[ ${mode} == single ]] && echo 'one port selecting both VFs' || echo 'one port per VF')): Ready after ${rc}s, ping ${res}/5"
      if [[ "${res}" -gt 0 ]]; then
        WORKING_MODE="${mode}"
        break
      fi
      delete_obj "${CHAIN_RES}/spike-chain-1"
    done
    [[ -n "${WORKING_MODE}" ]] || note "S3 no chain mode passed traffic between the two VFs"
  } >> "${f}" 2>&1
}

# ---------------------------------------------------------------- S5

s5() {
  local f="${OUT_DIR}/s5-chain-swap.txt" ev="${OUT_DIR}/s5-events.txt" mode t0
  mode="${WORKING_MODE:-pair}"
  : > "${ev}"
  event() { printf '%s %s\n' "$(now)" "$*" >> "${ev}"; }
  {
    hdr "S5 chain swap (mode=${mode})"
    if ! hk -n "${SPIKE_NS}" get "${CHAIN_RES}/spike-chain-1" >/dev/null 2>&1; then
      apply_chain spike-chain-1 "${mode}"
      wait_ready "${CHAIN_RES}/spike-chain-1" "$(now)"
    fi

    ip netns exec spike-a ping -D -O -i 0.2 -W 1 -w 150 "${SPIKE_IP_B%/*}" > "${OUT_DIR}/s5-ping.txt" 2>&1 &
    PING_PID=$!
    event "start: chain-1 only"
    sleep 10

    event "chain-2 applied with the same ports while chain-1 exists"
    apply_chain spike-chain-2 "${mode}"
    sleep 20
    echo "--- chain-2 conditions while chain-1 exists"
    conditions_of "${CHAIN_RES}/spike-chain-2"
    echo "--- chain-1 conditions while chain-2 exists"
    conditions_of "${CHAIN_RES}/spike-chain-1"
    ovs_snap "chain-1 + chain-2"
    note "S5 chain-2 (same ports) while chain-1 exists: $(conditions_of "${CHAIN_RES}/spike-chain-2" | grep '^Ready=' | head -n1)"

    event "chain-1 deleted (chain-2 only)"
    delete_obj "${CHAIN_RES}/spike-chain-1"
    sleep 20
    ovs_snap "chain-2 only"

    event "chain-2 deleted (no chain)"
    delete_obj "${CHAIN_RES}/spike-chain-2"
    sleep 15
    ovs_snap "no chain"

    event "chain-1 re-applied"
    t0="$(now)"
    apply_chain spike-chain-1 "${mode}"
    echo "chain-1 Ready after $(wait_ready "${CHAIN_RES}/spike-chain-1" "${t0}")s"
    event "chain-1 Ready"
    sleep 15

    kill "${PING_PID}" 2>/dev/null
    wait "${PING_PID}" 2>/dev/null
    PING_PID=""
    event "end"
  } >> "${f}" 2>&1

  awk -v evf="${ev}" '
    BEGIN { n = 0; while ((getline l < evf) > 0) { n++; split(l, a, " "); t[n] = a[1]; sub(/^[^ ]+ /, "", l); d[n] = l } }
    /^\[/ {
      ts = substr($1, 2, length($1) - 2) + 0; w = 1
      for (i = 1; i <= n; i++) if (ts >= t[i]) w = i
      if ($0 ~ /bytes from/) ok[w]++; else if ($0 ~ /no answer/) lost[w]++
    }
    END { for (i = 1; i < n; i++) printf "S5   %-62s replies=%d lost=%d\n", d[i], ok[i] + 0, lost[i] + 0 }
  ' "${OUT_DIR}/s5-ping.txt" | tee -a "${SUMMARY}" >&3
}

# ---------------------------------------------------------------- main

need_cmd "${KUBECTL}"
need_cmd ip
need_cmd awk
need_cmd base64
[[ ${EUID} -eq 0 ]] || { echo "run as root (sysfs, netns, VF ops)" >&2; exit 1; }

if [[ ! -s "${TENANT_KC}" ]]; then
  hk -n "${DPF_NS}" get secret "${DPU_CLUSTER}-admin-kubeconfig" \
    -o jsonpath='{.data.admin\.conf}' 2>/dev/null | base64 -d > "${TENANT_KC}" 2>/dev/null || true
fi

note "spike ${STAMP} x86-node=${HOST_NODE} active=${ACTIVE} dpu-ssh=$([[ -n "${DPU_IP:-}" ]] && echo yes || echo no)"
echo "writing to ${OUT_DIR}" >&3

s1
s2
s6_static

if [[ "${ACTIVE}" == "1" ]]; then
  need_cmd ping
  if ! hk get dpu -A -o jsonpath='{.items[*].status.phase}' 2>/dev/null | grep -qw Ready; then
    note "ACTIVE skipped: no DPF DPU in phase Ready"
  else
    [[ -n "${PF_PCI}" ]] || PF_PCI="$(bf_pfs | sort | head -n1)"
    PF_ND="$(netdev_of "${PF_PCI}")"
    if [[ -z "${VF_A}" || -z "${VF_B}" ]]; then
      read -r VF_A VF_B <<< "$(pick_vfs | tr '\n' ' ')"
    fi
    if [[ -z "${PF_ND}" || -z "${VF_A}" || -z "${VF_B}" ]]; then
      note "ACTIVE skipped: need a PF netdev and two spare VFs (PF=${PF_PCI:-?} netdev=${PF_ND:-?} VF_A=${VF_A:-?} VF_B=${VF_B:-?})"
    else
      note "ACTIVE using PF ${PF_PCI} (${PF_ND}), spare VFs ${VF_A} and ${VF_B}, namespace ${SPIKE_NS}"
      trap cleanup EXIT INT TERM
      s6_active "${PF_ND}" "${VF_A}"
      if setup_netns spike-a "${VF_A}" "${SPIKE_IP_A}" &&
          setup_netns spike-b "${VF_B}" "${SPIKE_IP_B}"; then
        s3_s4
        s5
      else
        note "ACTIVE: could not move VFs into netns (see stderr); S3-S5 skipped"
      fi
      cleanup
    fi
  fi
else
  note "ACTIVE=0: S3, S4, S5 and the PF-side half of S6 not run"
fi

tar -czf "${OUT_DIR}.tgz" -C "$(dirname "${OUT_DIR}")" "$(basename "${OUT_DIR}")"
echo >&3
echo "DONE. Summary: ${SUMMARY}" >&3
echo "Send back: ${OUT_DIR}.tgz (contains serials/addresses; share privately)" >&3
