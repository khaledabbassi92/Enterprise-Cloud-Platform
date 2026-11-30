#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! kind get clusters | grep -qx enterprise-platform; then
  kind create cluster --name enterprise-platform --config kubernetes/config/kind-config.yaml
fi

docker build -t enterprise-platform-api:local .
kind load docker-image enterprise-platform-api:local --name enterprise-platform
kubectl apply -f kubernetes/namespaces/
kubectl apply -f kubernetes/local/
kubectl apply -f kubernetes/app/
kubectl -n development rollout status deployment/localstack --timeout=180s
kubectl -n development rollout status deployment/platform-api --timeout=180s
echo "Kubernetes platform is available at http://localhost:8080/docs"
