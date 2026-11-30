param(
    [string]$ClusterName = "enterprise-platform"
)

$ErrorActionPreference = "Stop"

Write-Host "Applying local security baseline manifests..."
kubectl get nodes
if ($LASTEXITCODE -ne 0) { throw "Kubernetes cluster is not reachable" }

kubectl apply -f .\security\namespaces.yaml

kubectl apply -f .\security\rbac\platform-api.yaml
kubectl apply -f .\security\networkpolicies.yaml
kubectl apply -f .\security\openbao\openbao.yaml

Write-Host "Checking required Secrets (values are never displayed)..."
kubectl get secret platform-api-secrets -n platform *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Warning "platform-api-secrets is missing. Create it using the keys documented in security/BASELINE.md before deploying the API."
} else {
    docker build -t enterprise-platform-api:0.2.0 .\platform\api
    if ($LASTEXITCODE -ne 0) { throw "API image build failed" }
    kind load docker-image enterprise-platform-api:0.2.0 --name $ClusterName
    if ($LASTEXITCODE -ne 0) { throw "Could not load API image into kind cluster '$ClusterName'" }
    kubectl apply -f .\platform\api\api-deployment.yaml
}

if (Get-Command openssl -ErrorAction SilentlyContinue) {
    & .\scripts\enable-gateway-tls.ps1
} else {
    Write-Warning "OpenSSL was not found; gateway TLS was not applied. Run scripts/enable-gateway-tls.ps1 after installing OpenSSL."
}

Write-Host "Applied. Now run .\scripts\verify-security.ps1 and perform the network isolation tests documented in security/BASELINE.md."
