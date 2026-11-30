$ErrorActionPreference = "Stop"

Write-Host "Creating secrets namespace..."
kubectl create namespace secrets --dry-run=client -o yaml |
    kubectl apply -f -

Write-Host "Deploying OpenBao..."
kubectl apply -f .\security\openbao\openbao.yaml

Write-Host "Waiting for OpenBao..."
kubectl rollout status deployment/openbao -n secrets --timeout=120s

Write-Host "OpenBao deployment status:"
kubectl get pods,services -n secrets
