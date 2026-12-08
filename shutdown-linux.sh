#!/usr/bin/env bash
#
# Safely stop an existing Enterprise Cloud Platform Kind cluster.
# Does not delete the cluster, PVCs, Secrets, credentials or recovery keys.
#
set -Eeuo pipefail
CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
STOP_TIMEOUT_SECONDS="${STOP_TIMEOUT_SECONDS:-30}"
fail() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }
command -v docker >/dev/null 2>&1 || fail "Required command not found: docker"
docker info >/dev/null 2>&1 || fail "Docker Engine is unavailable or current user cannot access it."
mapfile -t NODES < <(docker ps -aq --filter "label=io.x-k8s.kind.cluster=$CLUSTER_NAME")
if (("${#NODES[@]}" == 0)); then
  printf '[INFO] No Kind node containers found for %s; nothing to stop.\n' "$CLUSTER_NAME"
  exit 0
fi
printf '[INFO] Stopping Kind cluster %s without deleting it\n' "$CLUSTER_NAME"
for node in "${NODES[@]}"; do
  state="$(docker inspect --format '{{.State.Running}}' "$node")"
  if [[ "$state" == "true" ]]; then docker stop --time "$STOP_TIMEOUT_SECONDS" "$node" >/dev/null; fi
done
printf '\n[SUCCESS] Cluster stopped. PVCs, Secrets, OpenBao data and recovery files were not deleted.\n'
