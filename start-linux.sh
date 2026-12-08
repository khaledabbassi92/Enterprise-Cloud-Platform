#!/usr/bin/env bash
#
# Resume an existing Enterprise Cloud Platform kind cluster on Linux.
# This is a lifecycle script: it preserves cluster data, PVCs, Secrets and keys.
#
set -Eeuo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
CONTEXT="kind-${CLUSTER_NAME}"
API_TIMEOUT_SECONDS="${API_TIMEOUT_SECONDS:-180}"
ROLLOUT_TIMEOUT="${ROLLOUT_TIMEOUT:-180s}"

log() { printf '\n[INFO] %s\n' "$*"; }
fail() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

for command in docker kubectl; do
  command -v "$command" >/dev/null 2>&1 || fail "Required command not found: $command"
done

docker info >/dev/null 2>&1 || fail "Docker Engine is unavailable. Start Docker and retry."

mapfile -t NODES < <(docker ps -aq --filter "label=io.x-k8s.kind.cluster=${CLUSTER_NAME}")
(("${#NODES[@]}" > 0)) || fail "No existing kind nodes found for '${CLUSTER_NAME}'. This script resumes an existing cluster; it does not perform first-time provisioning. Keep the existing cluster and credentials intact."

log "Starting stopped kind node containers for ${CLUSTER_NAME}"
for node in "${NODES[@]}"; do
  state="$(docker inspect --format '{{.State.Running}}' "$node")"
  if [[ "$state" != "true" ]]; then
    docker start "$node" >/dev/null
  fi
done

log "Waiting for Kubernetes API"
deadline=$((SECONDS + API_TIMEOUT_SECONDS))
until kubectl --context "$CONTEXT" cluster-info >/dev/null 2>&1; do
  (( SECONDS < deadline )) || fail "Kubernetes API did not recover within ${API_TIMEOUT_SECONDS}s."
  sleep 2
done

kubectl config use-context "$CONTEXT" >/dev/null
log "Waiting for cluster nodes to become Ready"
kubectl --context "$CONTEXT" wait --for=condition=Ready nodes --all --timeout="$ROLLOUT_TIMEOUT"

log "Checking Calico networking"
kubectl --context "$CONTEXT" rollout status daemonset/calico-node -n kube-system --timeout="$ROLLOUT_TIMEOUT"
kubectl --context "$CONTEXT" rollout status deployment/calico-kube-controllers -n kube-system --timeout="$ROLLOUT_TIMEOUT"

log "Checking platform workloads"
kubectl --context "$CONTEXT" rollout status statefulset/postgres -n platform --timeout="$ROLLOUT_TIMEOUT"
kubectl --context "$CONTEXT" rollout status deployment/redis -n platform --timeout="$ROLLOUT_TIMEOUT"
kubectl --context "$CONTEXT" rollout status statefulset/openbao -n secrets --timeout="$ROLLOUT_TIMEOUT"
kubectl --context "$CONTEXT" rollout status deployment/platform-api -n platform --timeout="$ROLLOUT_TIMEOUT"
kubectl --context "$CONTEXT" rollout status deployment/platform-gateway -n platform --timeout="$ROLLOUT_TIMEOUT"

log "Final cluster status"
kubectl --context "$CONTEXT" get nodes -o wide
kubectl --context "$CONTEXT" get pods -n platform
kubectl --context "$CONTEXT" get pods -n secrets

printf '\n[SUCCESS] Enterprise Cloud Platform is running. Context: %s\n' "$CONTEXT"
