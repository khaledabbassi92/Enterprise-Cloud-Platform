$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

$clusters = kind get clusters
if ($clusters -notcontains "enterprise-platform") {
    kind create cluster --name enterprise-platform --config kubernetes/config/kind-config.yaml
    if ($LASTEXITCODE -ne 0) { throw "kind cluster creation failed." }
}

& .\scripts\install-calico.ps1 -ClusterName enterprise-platform

docker build -t enterprise-platform-api:local .
if ($LASTEXITCODE -ne 0) { throw "Container build failed." }

kind load docker-image enterprise-platform-api:local --name enterprise-platform
if ($LASTEXITCODE -ne 0) { throw "Loading image into kind failed." }

kubectl apply -f kubernetes/namespaces/
kubectl apply -f kubernetes/local/
kubectl apply -f kubernetes/app/
kubectl -n development rollout status deployment/localstack --timeout=180s
kubectl -n development rollout status deployment/platform-api --timeout=180s

Write-Host "Kubernetes platform is available at http://localhost:8080/docs" -ForegroundColor Green
