#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! kind get clusters | grep -qx enterprise-platform; then
  kind create cluster --name enterprise-platform --config kubernetes/config/kind-config.yaml
fi

# The kind profile disables kindnet so Calico can enforce NetworkPolicies.
if kubectl get daemonset kindnet -n kube-system --ignore-not-found -o name | grep -q .; then
  echo "kindnet is installed; recreate the cluster using kubernetes/config/kind-config.yaml" >&2
  exit 1
fi
if ! kubectl get daemonset calico-node -n kube-system --ignore-not-found -o name | grep -q .; then
  kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.0/manifests/calico.yaml
fi
kubectl rollout status daemonset/calico-node -n kube-system --timeout=300s
kubectl rollout status deployment/calico-kube-controllers -n kube-system --timeout=300s

docker build -t enterprise-platform-api:local .
kind load docker-image enterprise-platform-api:local --name enterprise-platform
kubectl apply -f kubernetes/namespaces/
kubectl apply -f kubernetes/local/
kubectl apply -f kubernetes/app/
kubectl -n development rollout status deployment/localstack --timeout=180s
kubectl -n development rollout status deployment/platform-api --timeout=180s
echo "Kubernetes platform is available at http://localhost:8080/docs"
