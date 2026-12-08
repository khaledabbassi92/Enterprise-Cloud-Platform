#!/usr/bin/env bash
#
# Recover and validate an existing Enterprise Cloud Platform Kind cluster.
# Does not delete/recreate clusters, PVCs, Secrets, credentials or recovery keys.
#
set -Eeuo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
CONTEXT="kind-${CLUSTER_NAME}"
API_TIMEOUT_SECONDS="${API_TIMEOUT_SECONDS:-180}"
COMPONENT_TIMEOUT_SECONDS="${COMPONENT_TIMEOUT_SECONDS:-300}"
CALICO_VERSION="${CALICO_VERSION:-v3.33.0}"
LOCAL_PATH_VERSION="${LOCAL_PATH_VERSION:-v0.0.30}"
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

log()  { printf '\n[INFO] %s\n' "$*"; }
warn() { printf '\n[WARN] %s\n' "$*" >&2; }
fail() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }
require() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

for cmd in docker kubectl kind curl; do require "$cmd"; done
docker info >/dev/null 2>&1 || fail "Docker Engine is unavailable or current user cannot access it."
kind version >/dev/null 2>&1 || fail "Kind is installed but cannot run."

CONFIG="$ROOT_DIR/kubernetes/config/kind-config.yaml"
[[ -f "$CONFIG" ]] || fail "Kind config not found: $CONFIG"

# Confirm the intended cluster exists. Never create a second cluster silently.
if ! kind get clusters | grep -Fxq "$CLUSTER_NAME"; then
  fail "Kind cluster '$CLUSTER_NAME' does not exist. This recovery script will not create or replace a cluster. Use the reviewed provisioning workflow first."
fi

mapfile -t NODES < <(docker ps -aq --filter "label=io.x-k8s.kind.cluster=$CLUSTER_NAME")
(("${#NODES[@]}" > 0)) || fail "Kind reports the cluster but no node containers were found."

log "Starting stopped Kind node containers"
for node in "${NODES[@]}"; do
  state="$(docker inspect --format '{{.State.Running}}' "$node")"
  if [[ "$state" != "true" ]]; then docker start "$node" >/dev/null; fi
done

log "Waiting for Kubernetes API (nodes may remain NotReady until Calico is installed)"
deadline=$((SECONDS + API_TIMEOUT_SECONDS))
until kubectl --context "$CONTEXT" cluster-info >/dev/null 2>&1; do
  (( SECONDS < deadline )) || fail "Kubernetes API did not recover within ${API_TIMEOUT_SECONDS}s."
  sleep 2
done
kubectl config use-context "$CONTEXT" >/dev/null

# This cluster profile disables kindnet. Calico must be present before node readiness.
if kubectl --context "$CONTEXT" get daemonset kindnet -n kube-system --ignore-not-found -o name | grep -q .; then
  fail "kindnet exists, but this cluster's security profile requires disableDefaultCNI=true and Calico. Refusing to layer Calico over kindnet."
fi

if ! kubectl --context "$CONTEXT" get daemonset calico-node -n kube-system --ignore-not-found -o name | grep -q .; then
  log "Calico is missing; installing pinned Calico $CALICO_VERSION"
  curl --fail --location --retry 3 --retry-delay 2 \
    "https://raw.githubusercontent.com/projectcalico/calico/$CALICO_VERSION/manifests/calico.yaml" \
    | kubectl --context "$CONTEXT" apply -f -
else
  log "Calico DaemonSet already exists; preserving current installation"
fi

log "Waiting for Calico node agents"
kubectl --context "$CONTEXT" rollout status daemonset/calico-node -n kube-system --timeout="${COMPONENT_TIMEOUT_SECONDS}s"
log "Waiting for Calico controllers"
kubectl --context "$CONTEXT" rollout status deployment/calico-kube-controllers -n kube-system --timeout="${COMPONENT_TIMEOUT_SECONDS}s"

log "Waiting for all Kubernetes nodes to become Ready (CNI is now installed)"
kubectl --context "$CONTEXT" wait --for=condition=Ready nodes --all --timeout="${COMPONENT_TIMEOUT_SECONDS}s"

# Install/verify local-path only after the CNI and nodes are healthy.
if ! kubectl --context "$CONTEXT" get deployment local-path-provisioner -n local-path-storage >/dev/null 2>&1; then
  log "Installing local-path storage provisioner $LOCAL_PATH_VERSION"
  curl --fail --location --retry 3 --retry-delay 2 \
    "https://raw.githubusercontent.com/rancher/local-path-provisioner/$LOCAL_PATH_VERSION/deploy/local-path-storage.yaml" \
    | kubectl --context "$CONTEXT" apply -f -
fi
kubectl --context "$CONTEXT" rollout status deployment/local-path-provisioner -n local-path-storage --timeout="${COMPONENT_TIMEOUT_SECONDS}s"
kubectl --context "$CONTEXT" get storageclass local-path >/dev/null 2>&1 || fail "local-path StorageClass is missing."

# Ensure local-path is the default without changing any other storage settings.
kubectl --context "$CONTEXT" annotate storageclass local-path storageclass.kubernetes.io/is-default-class=true --overwrite >/dev/null

log "Checking critical platform resources"
for ns in platform secrets; do
  kubectl --context "$CONTEXT" get namespace "$ns" >/dev/null 2>&1 || warn "Namespace '$ns' does not exist yet."
done

# Database and cache should become Ready. OpenBao is intentionally handled
# separately: a sealed OpenBao pod can be Running but not Ready.
if kubectl --context "$CONTEXT" get statefulset postgres -n platform >/dev/null 2>&1; then
  kubectl --context "$CONTEXT" rollout status statefulset/postgres -n platform --timeout="${COMPONENT_TIMEOUT_SECONDS}s"
else
  warn "PostgreSQL StatefulSet not found; platform may not have been provisioned."
fi
if kubectl --context "$CONTEXT" get deployment redis -n platform >/dev/null 2>&1; then
  kubectl --context "$CONTEXT" rollout status deployment/redis -n platform --timeout="${COMPONENT_TIMEOUT_SECONDS}s"
else
  warn "Redis Deployment not found; platform may not have been provisioned."
fi

if kubectl --context "$CONTEXT" get statefulset openbao -n secrets >/dev/null 2>&1; then
  log "Waiting for OpenBao container to start (not for Ready: it may require unsealing)"
  deadline=$((SECONDS + COMPONENT_TIMEOUT_SECONDS))
  until kubectl --context "$CONTEXT" get pod openbao-0 -n secrets -o jsonpath='{.status.phase}' 2>/dev/null | grep -qx Running; do
    (( SECONDS < deadline )) || { warn "OpenBao pod did not reach Running. Inspect: kubectl --context $CONTEXT describe pod -n secrets"; break; }
    sleep 3
  done
  status_json=''
  if status_json="$(kubectl --context "$CONTEXT" exec -n secrets openbao-0 -- bao status -format=json 2>/dev/null)"; then
    status_rc=0
  else
    status_rc=$? # bao status returns 2 when initialized but sealed
  fi
  if [[ "$status_rc" -eq 0 || "$status_rc" -eq 2 ]] && grep -q '"sealed"[[:space:]]*:[[:space:]]*true' <<<"$status_json"; then
    warn "OpenBao is sealed. Do not initialize it again. Use the existing recovery material and perform the unseal/provisioning procedure."
  elif [[ "$status_rc" -eq 0 ]] && grep -q '"sealed"[[:space:]]*:[[:space:]]*false' <<<"$status_json"; then
    log "OpenBao reports unsealed."
  else
    warn "Could not determine OpenBao seal status. Check pod logs and existing recovery material; do not reinitialize."
  fi
else
  warn "OpenBao StatefulSet not found."
fi

log "Cluster and infrastructure status"
kubectl --context "$CONTEXT" get nodes -o wide
kubectl --context "$CONTEXT" get pods -A -o wide

printf '\n[SUCCESS] Cluster recovery and CNI/storage checks completed. This script does not initialize OpenBao or rebuild application images.\n'
