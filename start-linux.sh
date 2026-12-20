#!/usr/bin/env bash
# Lightweight Linux entrypoint. All orchestration lives in scripts/platform_ctl/.
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
MODE="${MODE:-kubernetes}"

command -v python3 >/dev/null 2>&1 || {
    echo "[ERROR] python3 is required to run the platform orchestrator." >&2
    exit 1
}

ARGS=(start --mode "$MODE" --cluster-name "$CLUSTER_NAME" --run-tests)
if [[ "${SKIP_BUILD:-0}" == "1" ]]; then
    ARGS+=(--skip-build)
fi
if [[ "${SKIP_NETWORK_TESTS:-0}" == "1" ]]; then
    ARGS+=(--skip-network-tests)
fi

PYTHONPATH="$ROOT_DIR/scripts${PYTHONPATH:+:$PYTHONPATH}" \
    exec python3 -m platform_ctl "${ARGS[@]}" "$@"
