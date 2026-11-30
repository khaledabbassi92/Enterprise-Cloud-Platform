$ErrorActionPreference = "Stop"

Write-Host "=== Python compile ==="
python -m compileall -q .\platform\api\app
if ($LASTEXITCODE -ne 0) { throw "Python compilation failed" }

Write-Host "=== API tests ==="
Push-Location .\platform\api
try {
    python -m pytest -q .\tests
    if ($LASTEXITCODE -ne 0) { throw "API tests failed" }
}
finally {
    Pop-Location
}

Write-Host "=== Kubernetes state ==="
kubectl get nodes
kubectl get pods -n platform -o wide
kubectl get pods -n secrets -o wide
kubectl get serviceaccounts,networkpolicies -n platform
kubectl get networkpolicies -n secrets

Write-Host "=== API rollout ==="
kubectl rollout status deployment/platform-api -n platform --timeout=120s

Write-Host "Verification commands completed. NetworkPolicy enforcement still requires a supporting CNI and explicit connectivity tests."
