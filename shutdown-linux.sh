#!/usr/bin/env bash
# Safely shut down the Linux Kind platform without deleting persistent data.
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-enterprise-platform}"

command -v pwsh >/dev/null 2>&1 || { echo "[ERROR] PowerShell 7 (pwsh) is required." >&2; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "[ERROR] docker is required." >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "[ERROR] Docker Engine is unavailable." >&2; exit 1; }

exec pwsh -NoLogo -NoProfile -File "$ROOT_DIR/shutdown-windows.ps1" -Mode Kubernetes -ClusterName "$CLUSTER_NAME"
