#!/usr/bin/env bash
# One-shot: make a lab k3s control plane look kubeadm-joinable for DPF hostagent.
#
# DPF DPU agents run `kubeadm join` against the static DPUCluster kubeconfig
# target. Stock k3s has no kube-public/cluster-info, bootstrap tokens, or
# kubeadm-config — join fails with Unauthorized / missing ConfigMaps.
#
# Run once per lab cluster (host), as root or with kubectl admin + sudo for k3s:
#   ./scripts/platform/k3s-kubeadm-join-surface.sh
#   API_SERVER_HOST=172.22.1.5 ./scripts/platform/k3s-kubeadm-join-surface.sh
#
# Optional:
#   BOOTSTRAP_TOKEN=a8ca62.8c82cee38e0b0cc2  # reuse an existing DPF join token
#   SKIP_K3S_ANON=1                         # do not patch /etc/rancher/k3s/config.yaml
#   SKIP_ARGO=1                             # do not enable Apps in dpf-operator-system
set -euo pipefail

KUBECTL="${KUBECTL:-kubectl}"
API_SERVER_HOST="${API_SERVER_HOST:-}"
ARGO_NS="${ARGO_NS:-argocd}"
DPF_NS="${DPF_NS:-dpf-operator-system}"

log() { printf '+ %s\n' "$*"; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || { echo "missing command: $1" >&2; exit 1; }
}

need_cmd "$KUBECTL"
need_cmd python3

if [[ -z "$API_SERVER_HOST" ]]; then
  API_SERVER_HOST="$("$KUBECTL" get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || true)"
fi
if [[ -z "$API_SERVER_HOST" || "$API_SERVER_HOST" == "127.0.0.1" ]]; then
  echo "Set API_SERVER_HOST to a DPU-reachable API IP (not 127.0.0.1)" >&2
  exit 1
fi
API_SERVER="https://${API_SERVER_HOST}:6443"
log "API_SERVER=$API_SERVER"

# --- k3s anonymous auth (required for cluster-info discovery) ---
if [[ "${SKIP_K3S_ANON:-}" != "1" ]]; then
  if [[ -d /etc/rancher/k3s ]]; then
    CFG=/etc/rancher/k3s/config.yaml
    if [[ -f "$CFG" ]] && grep -q 'anonymous-auth=true' "$CFG"; then
      log "k3s already has anonymous-auth=true"
    else
      log "enabling kube-apiserver anonymous-auth on k3s (restart required)"
      sudo mkdir -p /etc/rancher/k3s
      if [[ -f "$CFG" ]]; then sudo cp -a "$CFG" "${CFG}.bak.$(date +%s)"; fi
      if [[ -f "$CFG" ]] && grep -q '^kube-apiserver-arg:' "$CFG"; then
        grep -q 'anonymous-auth=true' "$CFG" || \
          printf '  - "anonymous-auth=true"\n' | sudo tee -a "$CFG" >/dev/null
      else
        printf '\nkube-apiserver-arg:\n  - "anonymous-auth=true"\n' | sudo tee -a "$CFG" >/dev/null
      fi
      sudo systemctl restart k3s
      for i in $(seq 1 60); do
        "$KUBECTL" get --raw=/readyz >/dev/null 2>&1 && break
        sleep 2
      done
      "$KUBECTL" get --raw=/readyz >/dev/null
      log "k3s API ready"
    fi
  else
    log "no /etc/rancher/k3s — skip anonymous-auth (set apiserver flag yourself if needed)"
  fi
fi

# --- cluster-info + anonymous RBAC ---
CA="$("$KUBECTL" config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')"
[[ -n "$CA" ]] || { echo "could not read cluster CA from kubeconfig" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/cluster-info-kubeconfig.yaml" <<EOF
apiVersion: v1
kind: Config
clusters:
- cluster:
    certificate-authority-data: ${CA}
    server: ${API_SERVER}
  name: ""
contexts: []
users: []
current-context: ""
preferences: {}
EOF

log "apply kube-public/cluster-info"
"$KUBECTL" -n kube-public create configmap cluster-info \
  --from-file=kubeconfig="$TMP/cluster-info-kubeconfig.yaml" \
  -o yaml --dry-run=client | "$KUBECTL" apply -f -

log "anonymous Role/RoleBinding for cluster-info"
"$KUBECTL" apply -f - <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: kubeadm:bootstrap-signer-clusterinfo
  namespace: kube-public
rules:
- apiGroups: [""]
  resources: ["configmaps"]
  resourceNames: ["cluster-info"]
  verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: kubeadm:bootstrap-signer-clusterinfo
  namespace: kube-public
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: kubeadm:bootstrap-signer-clusterinfo
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: User
  name: system:anonymous
EOF

# --- bootstrap token (reuse DPF join secret if present) ---
TOKEN_ID=""
TOKEN_SECRET=""
if [[ -n "${BOOTSTRAP_TOKEN:-}" ]]; then
  TOKEN_ID="${BOOTSTRAP_TOKEN%%.*}"
  TOKEN_SECRET="${BOOTSTRAP_TOKEN#*.}"
elif JOIN_CMD="$("$KUBECTL" -n "$DPF_NS" get secret -o name 2>/dev/null | grep kubeadm-join | head -1 || true)" \
  && [[ -n "$JOIN_CMD" ]]; then
  JOIN="$("$KUBECTL" -n "$DPF_NS" get "${JOIN_CMD#*/}" -o jsonpath='{.data.join}' | base64 -d)"
  # kubeadm join HOST --token ID.SECRET ...
  TOKEN="$(echo "$JOIN" | sed -n 's/.*--token \([^ ]*\).*/\1/p')"
  TOKEN_ID="${TOKEN%%.*}"
  TOKEN_SECRET="${TOKEN#*.}"
  log "reusing token from $JOIN_CMD ($TOKEN_ID)"
fi

if [[ -z "$TOKEN_ID" || -z "$TOKEN_SECRET" || "$TOKEN_ID" == "$TOKEN_SECRET" ]]; then
  TOKEN_ID="$(openssl rand -hex 3)"
  TOKEN_SECRET="$(openssl rand -hex 8)"
  log "generated bootstrap token id=$TOKEN_ID"
fi

EXP="$(date -u -d '+24 hours' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v+24H +%Y-%m-%dT%H:%M:%SZ)"
log "bootstrap-token-$TOKEN_ID exp=$EXP"
"$KUBECTL" apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: bootstrap-token-${TOKEN_ID}
  namespace: kube-system
type: bootstrap.kubernetes.io/token
stringData:
  description: "lab k3s join surface for DPF"
  token-id: "${TOKEN_ID}"
  token-secret: "${TOKEN_SECRET}"
  expiration: "${EXP}"
  usage-bootstrap-authentication: "true"
  usage-bootstrap-signing: "true"
  auth-extra-groups: "system:bootstrappers:kubeadm:default-node-token"
EOF

# --- kubeadm join RBAC ---
log "kubeadm bootstrap ClusterRoleBindings + get-nodes"
"$KUBECTL" apply -f - <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubeadm:kubelet-bootstrap
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: system:node-bootstrapper
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:bootstrappers:kubeadm:default-node-token
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubeadm:node-autoapprove-bootstrap
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: system:certificates.k8s.io:certificatesigningrequests:nodeclient
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:bootstrappers:kubeadm:default-node-token
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubeadm:node-autoapprove-certificate-rotation
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: system:certificates.k8s.io:certificatesigningrequests:selfnodeclient
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:nodes
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: kubeadm:get-nodes
rules:
- apiGroups: [""]
  resources: ["nodes"]
  verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubeadm:get-nodes
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: kubeadm:get-nodes
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:bootstrappers:kubeadm:default-node-token
EOF

# --- kubeadm-config + kubelet-config ---
K8S_VER="$("$KUBECTL" version -o json | python3 -c 'import sys,json; print(json.load(sys.stdin)["serverVersion"]["gitVersion"].split("+")[0])')"
log "kubeadm-config / kubelet-config for $K8S_VER"
"$KUBECTL" apply -f - <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: kubeadm-config
  namespace: kube-system
data:
  ClusterConfiguration: |
    apiVersion: kubeadm.k8s.io/v1beta4
    kind: ClusterConfiguration
    kubernetesVersion: ${K8S_VER}
    controlPlaneEndpoint: ${API_SERVER_HOST}:6443
    networking:
      dnsDomain: cluster.local
      podSubnet: 10.42.0.0/16
      serviceSubnet: 10.43.0.0/16
    apiServer: {}
    controllerManager: {}
    scheduler: {}
    etcd:
      local: {}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: kubelet-config
  namespace: kube-system
data:
  kubelet: |
    apiVersion: kubelet.config.k8s.io/v1beta1
    kind: KubeletConfiguration
    cgroupDriver: systemd
    failSwapOn: false
    authentication:
      anonymous:
        enabled: false
      webhook:
        enabled: true
    authorization:
      mode: Webhook
    clusterDNS:
    - 10.43.0.10
    clusterDomain: cluster.local
    rotateCertificates: true
    serverTLSBootstrap: true
EOF

"$KUBECTL" apply -f - <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: kubeadm:nodes-kubeadm-config
  namespace: kube-system
rules:
- apiGroups: [""]
  resources: ["configmaps"]
  resourceNames: ["kubeadm-config", "kubelet-config", "kube-proxy"]
  verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: kubeadm:nodes-kubeadm-config
  namespace: kube-system
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: kubeadm:nodes-kubeadm-config
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:bootstrappers:kubeadm:default-node-token
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: system:nodes
EOF

# --- JWS on cluster-info (k3s often has no bootstrap-signer loop) ---
log "sign cluster-info JWS for token $TOKEN_ID"
TOKEN_ID="$TOKEN_ID" TOKEN_SECRET="$TOKEN_SECRET" python3 - <<'PY'
import base64, hashlib, hmac, json, os, pathlib, subprocess, sys
try:
    import yaml
except ImportError:
    subprocess.check_call([sys.executable, "-m", "pip", "install", "--user", "pyyaml"])
    import yaml

def b64url(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

token_id = os.environ["TOKEN_ID"]
token_secret = os.environ["TOKEN_SECRET"]
cm = subprocess.check_output(["kubectl", "-n", "kube-public", "get", "cm", "cluster-info", "-o", "yaml"], text=True)
doc = yaml.safe_load(cm)
content = doc["data"]["kubeconfig"]
header = b64url(json.dumps({"alg": "HS256", "kid": token_id}, separators=(",", ":")).encode())
payload = b64url(content.encode())
sig = b64url(hmac.new(token_secret.encode(), f"{header}.{payload}".encode(), hashlib.sha256).digest())
doc["data"][f"jws-kubeconfig-{token_id}"] = f"{header}..{sig}"
path = pathlib.Path("/tmp/cluster-info-signed.yaml")
path.write_text(yaml.safe_dump(doc, default_flow_style=False))
subprocess.check_call(["kubectl", "apply", "-f", str(path)])
print("jws ok")
PY

# --- optional Argo apps-in-any-namespace for DPF ---
if [[ "${SKIP_ARGO:-}" != "1" ]] && "$KUBECTL" get ns "$ARGO_NS" >/dev/null 2>&1; then
  # Comma-separated only — never Helm list form "[argocd dpf-operator-system]".
  ARGO_APP_NS="${ARGO_NS},${DPF_NS}"
  log "Argo CD: application.namespaces=$ARGO_APP_NS"
  "$KUBECTL" -n "$ARGO_NS" patch cm argocd-cmd-params-cm --type merge \
    -p "{\"data\":{\"application.namespaces\":\"${ARGO_APP_NS}\"}}" 2>/dev/null || \
    "$KUBECTL" -n "$ARGO_NS" create cm argocd-cmd-params-cm \
      --from-literal=application.namespaces="$ARGO_APP_NS"
  "$KUBECTL" -n "$ARGO_NS" patch appproject default --type merge -p \
    "{\"spec\":{\"sourceNamespaces\":[\"${DPF_NS}\"],\"destinations\":[{\"namespace\":\"*\",\"server\":\"*\"}]}}" \
    2>/dev/null || true
  if "$KUBECTL" -n "$DPF_NS" get dpfoperatorconfig dpfoperatorconfig >/dev/null 2>&1; then
    "$KUBECTL" -n "$DPF_NS" patch dpfoperatorconfig dpfoperatorconfig --type merge -p \
      "{\"spec\":{\"overrides\":{\"argoCDNamespace\":\"${ARGO_NS}\"}}}" || true
  fi
  "$KUBECTL" -n "$ARGO_NS" rollout restart deploy -l app.kubernetes.io/name=argocd-server 2>/dev/null || true
  "$KUBECTL" -n "$ARGO_NS" rollout restart statefulset -l app.kubernetes.io/name=argocd-application-controller 2>/dev/null || \
    "$KUBECTL" -n "$ARGO_NS" rollout restart deploy -l app.kubernetes.io/name=argocd-application-controller 2>/dev/null || true
fi

# --- verify ---
CODE="$(curl -k -s -o /dev/null -w '%{http_code}' "${API_SERVER}/api/v1/namespaces/kube-public/configmaps/cluster-info" || true)"
log "anonymous GET cluster-info HTTP $CODE (want 200)"
"$KUBECTL" -n kube-public get cm cluster-info -o jsonpath='{.data}' | tr ',' '\n' | head
echo
echo "Join surface ready. Token ${TOKEN_ID}.${TOKEN_SECRET}"
echo "If a DPU join secret already exists with a different token, either reuse"
echo "BOOTSTRAP_TOKEN=... or delete the DPU join secret so DPF regenerates it."
