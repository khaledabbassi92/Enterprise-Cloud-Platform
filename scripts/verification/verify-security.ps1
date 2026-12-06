$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Set-Location $root

Write-Host '=== Python compilation ===' -ForegroundColor Cyan
python -m compileall -q .\platform\api\app
if ($LASTEXITCODE -ne 0) { throw 'Python compilation failed.' }

Write-Host '=== API tests ===' -ForegroundColor Cyan
Push-Location .\platform\api
try {
    python -m pytest -q .\tests
    if ($LASTEXITCODE -ne 0) { throw 'API tests failed.' }
}
finally { Pop-Location }

Write-Host '=== Kubernetes cluster and workloads ===' -ForegroundColor Cyan
& kubectl get nodes
if ($LASTEXITCODE -ne 0) { throw 'Kubernetes API is unavailable.' }
& kubectl get pods -n platform -o wide
& kubectl get pods -n secrets -o wide
& kubectl get pvc -A

Write-Host '=== Required NetworkPolicies ===' -ForegroundColor Cyan
& kubectl get networkpolicies -A
if ($LASTEXITCODE -ne 0) { throw 'Could not list NetworkPolicies.' }

Write-Host '=== API rollout ===' -ForegroundColor Cyan
& kubectl rollout status deployment/platform-api -n platform --timeout=180s
if ($LASTEXITCODE -ne 0) { throw 'Platform API is not Ready.' }

Write-Host '=== OpenBao TLS and seal status ===' -ForegroundColor Cyan
& kubectl exec -n secrets openbao-0 -- bao status
if ($LASTEXITCODE -ne 0) { throw 'OpenBao CLI status failed. Check BAO_CACERT and the OpenBao TLS Secret.' }

Write-Host '=== OpenBao permissions smoke test ===' -ForegroundColor Cyan
& .\scripts\verification\test-openbao.ps1
if ($LASTEXITCODE -ne 0) { throw 'OpenBao smoke test failed.' }

Write-Host '=== NetworkPolicy enforcement ===' -ForegroundColor Cyan
& .\scripts\verification\verify-network-policies.ps1
if ($LASTEXITCODE -ne 0) { throw 'NetworkPolicy enforcement tests failed.' }

Write-Host 'All configured security checks passed. Review evidence/security/network-policy-tests.md.' -ForegroundColor Green
