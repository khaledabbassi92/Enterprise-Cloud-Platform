$ErrorActionPreference = "Continue"

Write-Host "`n========== KUBERNETES NODES =========="
kubectl get nodes

Write-Host "`n========== PLATFORM PODS =========="
kubectl get pods -n platform

Write-Host "`n========== OPENBAO =========="
kubectl get pods,services -n secrets

Write-Host "`n========== NETWORK POLICIES =========="
kubectl get networkpolicies -A

Write-Host "`n========== API TESTS =========="
python -m pytest -v

Write-Host "`n========== PYTHON SYNTAX =========="
python -m compileall .\platform\api\app

Write-Host "`n========== GIT CHECK =========="
git diff --check
