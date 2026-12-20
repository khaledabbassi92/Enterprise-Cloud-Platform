#!/usr/bin/env bash
# Linux deployment entrypoint: fail-fast tests, provisioning, and live verification.
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
SKIP_BUILD="${SKIP_BUILD:-0}"
CONTEXT="kind-${CLUSTER_NAME}"
GATEWAY_CA_FILE=""

cleanup() {
    if [[ -n "$GATEWAY_CA_FILE" && -f "$GATEWAY_CA_FILE" ]]; then
        rm -f "$GATEWAY_CA_FILE"
    fi
}
trap cleanup EXIT

log()  { printf '\n[INFO] %s\n' "$*"; }
fail() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }
require() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

for cmd in docker kind kubectl openssl pwsh python3 curl; do
    require "$cmd"
done

log "Checking Docker Engine and deployment tools"
docker info >/dev/null 2>&1 || fail "Docker Engine is unavailable or this user cannot access it."
kind version >/dev/null 2>&1 || fail "kind is installed but cannot run."
kubectl version --client >/dev/null 2>&1 || fail "kubectl is installed but cannot run."
openssl version >/dev/null 2>&1 || fail "OpenSSL is installed but cannot run."
pwsh -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.Major -ge 7' | grep -qx True || fail "PowerShell 7 or newer is required."
python3 -m pytest --version >/dev/null 2>&1 || fail "pytest is missing. Activate the project virtual environment and install platform/api/requirements-dev.txt."
curl --version >/dev/null 2>&1 || fail "curl is installed but cannot run."

cd "$ROOT_DIR"

log "Compiling the API"
python3 -m compileall -q "$ROOT_DIR/platform/api/app"

log "Running repository tests"
python3 -m pytest -q "$ROOT_DIR/tests"

log "Running API tests"
pushd "$ROOT_DIR/platform/api" >/dev/null
python3 -m pytest -q tests
popd >/dev/null

ARGS=(-Mode Kubernetes -ClusterName "$CLUSTER_NAME" -SkipNetworkTests)
if [[ "$SKIP_BUILD" == "1" ]]; then
    ARGS+=(-SkipBuild)
fi

log "Provisioning Enterprise Cloud Platform on cluster: $CLUSTER_NAME"
pwsh -NoLogo -NoProfile -File "$ROOT_DIR/start-windows.ps1" "${ARGS[@]}"

log "Verifying Calico and storage provisioner"
kubectl --context "$CONTEXT" rollout status daemonset/calico-node -n kube-system --timeout=300s
kubectl --context "$CONTEXT" rollout status deployment/calico-kube-controllers -n kube-system --timeout=300s
kubectl --context "$CONTEXT" rollout status deployment/local-path-provisioner -n local-path-storage --timeout=180s

log "Verifying persistent volume claims"
kubectl --context "$CONTEXT" wait --for=jsonpath='{.status.phase}'=Bound pvc/postgres-data-postgres-0 -n platform --timeout=180s
kubectl --context "$CONTEXT" wait --for=jsonpath='{.status.phase}'=Bound pvc/data-openbao-0 -n secrets --timeout=180s

if [[ "${SKIP_NETWORK_TESTS:-0}" != "1" ]]; then
    log "Running live NetworkPolicy enforcement tests"
    pwsh -NoLogo -NoProfile -File "$ROOT_DIR/scripts/verification/verify-network-policies.ps1"
else
    log "NetworkPolicy tests explicitly skipped by SKIP_NETWORK_TESTS=1"
fi

log "Checking API liveness and readiness through the HTTPS gateway"
GATEWAY_CA_FILE="$(mktemp)"
kubectl --context "$CONTEXT" get secret platform-gateway-tls -n platform     -o jsonpath='{.data.tls\.crt}' | base64 -d > "$GATEWAY_CA_FILE"

for endpoint in health/live health/ready; do
    curl --cacert "$GATEWAY_CA_FILE" --fail --silent --show-error \
        --retry 20 --retry-connrefused --retry-delay 2 --max-time 10 \
        "https://localhost:8443/$endpoint"
    printf '\n'
done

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

printf '\n[SUCCESS] Deployment and all configured verification stages completed.\n'
printf '[INFO] Credentials and OpenBao recovery files remain under: %s/.enterprise-platform\n' "$HOME"
