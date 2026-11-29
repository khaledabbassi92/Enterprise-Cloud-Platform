$ErrorActionPreference = "Continue"
Write-Host "`n===== ENTERPRISE CLOUD PLATFORM HEALTH =====" -ForegroundColor Cyan

Write-Host "`nDocker:"
docker info --format "Engine: {{.ServerVersion}}"

Write-Host "`nLocalStack:"
try {
    Invoke-RestMethod -Uri "http://localhost:4566/_localstack/health" -TimeoutSec 5 |
        ConvertTo-Json -Depth 5
} catch {
    Write-Warning "LocalStack unavailable: $($_.Exception.Message)"
}

Write-Host "`nAPI:"
try {
    Invoke-RestMethod -Uri "http://localhost:8000/healthz" -TimeoutSec 5 |
        ConvertTo-Json
    Invoke-RestMethod -Uri "http://localhost:8000/readyz" -TimeoutSec 5 |
        ConvertTo-Json -Depth 5
} catch {
    Write-Warning "API unavailable or not ready: $($_.Exception.Message)"
}

Write-Host "`nTerraform:"
terraform -version

Write-Host "`nKubernetes:"
kubectl get nodes 2>$null

Write-Host "`n===== CHECK COMPLETE =====" -ForegroundColor Cyan
