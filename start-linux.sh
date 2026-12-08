#!/usr/bin/env bash
# Full Linux lifecycle and post-deployment verification.
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
SKIP_BUILD="${SKIP_BUILD:-0}"

log()  { printf '\n[INFO] %s\n' "$*"; }
fail() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }
require() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

for cmd in docker kind kubectl openssl pwsh python3 curl; do require "$cmd"; done

docker info >/dev/null 2>&1 || fail "Docker Engine is unavailable or this user cannot access it."
kind version >/dev/null 2>&1 || fail "Kind is installed but cannot run."
kubectl version --client >/dev/null 2>&1 || fail "kubectl is installed but cannot run."
openssl version >/dev/null 2>&1 || fail "OpenSSL is installed but cannot run."
curl --version >/dev/null 2>&1 || fail "curl is installed but cannot run."
python3 -m pytest --version >/dev/null 2>&1 || fail "pytest is required. Install project test dependencies first."

ARGS=(-Mode Kubernetes -ClusterName "$CLUSTER_NAME" -SkipNetworkTests)
if [[ "$SKIP_BUILD" == "1" ]]; then ARGS+=(-SkipBuild); fi

cd "$ROOT_DIR"
log "Provisioning Enterprise Cloud Platform on cluster: $CLUSTER_NAME"
pwsh -NoLogo -NoProfile -File "$ROOT_DIR/start-linux.ps1" "${ARGS[@]}"

log "Compiling API"
python3 -m compileall -q "$ROOT_DIR/platform/api/app"

log "Running repository tests"
python3 -m pytest -q "$ROOT_DIR/tests"

log "Running API tests"
pushd "$ROOT_DIR/platform/api" >/dev/null
python3 -m pytest -q tests
popd >/dev/null

log "Verifying NetworkPolicy enforcement"
pwsh -NoLogo -NoProfile -File "$ROOT_DIR/scripts/verification/verify-network-policies.ps1"

CONTEXT="kind-$CLUSTER_NAME"
log "Checking HTTPS gateway"
curl --insecure --fail --silent --show-error https://localhost:8443/health/ready

log "Verifying final Kubernetes state"
kubectl --context "$CONTEXT" wait --for=condition=Ready nodes --all --timeout=180s
kubectl --context "$CONTEXT" rollout status deployment/platform-api -n platform --timeout=180s
kubectl --context "$CONTEXT" rollout status deployment/platform-gateway -n platform --timeout=180s
kubectl --context "$CONTEXT" rollout status statefulset/postgres -n platform --timeout=180s
kubectl --context "$CONTEXT" rollout status deployment/redis -n platform --timeout=180s
kubectl --context "$CONTEXT" rollout status statefulset/openbao -n secrets --timeout=180s

printf '\n===== NODES =====\n'
kubectl --context "$CONTEXT" get nodes -o wide
printf '\n===== CALICO =====\n'
kubectl --context "$CONTEXT" get daemonset calico-node -n kube-system
printf '\n===== STORAGE =====\n'
kubectl --context "$CONTEXT" get storageclass
kubectl --context "$CONTEXT" get pvc -A
printf '\n===== WORKLOADS =====\n'
kubectl --context "$CONTEXT" get pods -A -o wide

printf '\n[SUCCESS] Provisioning and configured verification tests completed.\n'
printf '[INFO] Credentials and OpenBao recovery files remain under: %s/.enterprise-platform\n' "$HOME"
