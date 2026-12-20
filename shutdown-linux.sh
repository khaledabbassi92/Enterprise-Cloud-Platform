#!/usr/bin/env bash
# Lightweight Linux shutdown entrypoint. Preserves persistent volumes and credentials.
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"
MODE="${MODE:-kubernetes}"

command -v python3 >/dev/null 2>&1 || {
    echo "[ERROR] python3 is required to run the platform orchestrator." >&2
    exit 1
}

PYTHONPATH="$ROOT_DIR/scripts${PYTHONPATH:+:$PYTHONPATH}" \
    exec python3 -m platform_ctl shutdown --mode "$MODE" --cluster-name "$CLUSTER_NAME" "$@"
