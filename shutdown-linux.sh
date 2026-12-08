#!/usr/bin/env bash
#
# Stop an existing Enterprise Cloud Platform kind cluster on Linux.
# Stops Docker containers only; does not delete the cluster or persistent data.
#
set -Eeuo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
STOP_TIMEOUT_SECONDS="${STOP_TIMEOUT_SECONDS:-30}"

log() { printf '\n[INFO] %s\n' "$*"; }
fail() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || fail "Required command not found: docker"
docker info >/dev/null 2>&1 || fail "Docker Engine is unavailable. Start Docker and retry."

mapfile -t NODES < <(docker ps -aq --filter "label=io.x-k8s.kind.cluster=${CLUSTER_NAME}")
(("${#NODES[@]}" > 0)) || {
  log "No kind node containers found for ${CLUSTER_NAME}; nothing to stop."
  exit 0
}

log "Stopping kind cluster ${CLUSTER_NAME} without deleting it"
for node in "${NODES[@]}"; do
  state="$(docker inspect --format '{{.State.Running}}' "$node")"
  if [[ "$state" == "true" ]]; then
    docker stop --time "$STOP_TIMEOUT_SECONDS" "$node" >/dev/null
  fi
done

printf '\n[SUCCESS] Cluster stopped. Kubernetes resources, PVCs, Secrets, OpenBao data and recovery files were not deleted.\n'
