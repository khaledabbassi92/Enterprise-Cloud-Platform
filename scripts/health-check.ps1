
Write-Host "`n===== PLATFORM HEALTH CHECK =====" -ForegroundColor Cyan

Write-Host "`nDocker:"
docker info --format "Engine: {{.ServerVersion}}"

Write-Host "`nLocalStack:"
try {
    Invoke-RestMethod `
        -Uri "http://localhost:4566/_localstack/health" `
        -TimeoutSec 5 | ConvertTo-Json -Depth 5
}
catch {
    Write-Host "LocalStack unavailable" -ForegroundColor Red
}

Write-Host "`nTerraform:"
terraform -version

Write-Host "`nKubernetes:"
kubectl get nodes 2>$null

Write-Host "`n===== CHECK COMPLETE =====" -ForegroundColor Cyan
