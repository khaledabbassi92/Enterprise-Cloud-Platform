
$ErrorActionPreference = "Stop"

$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

Write-Host "Starting Enterprise Cloud Platform..." -ForegroundColor Cyan

docker compose up -d

if ($LASTEXITCODE -ne 0) {
    throw "Docker Compose startup failed."
}

Write-Host "Waiting for LocalStack..."

$ready = $false

for ($i = 0; $i -lt 30; $i++) {
    try {
        $health = Invoke-RestMethod `
            -Uri "http://localhost:4566/_localstack/health" `
            -TimeoutSec 3

        $ready = $true
        break
    }
    catch {
        Start-Sleep -Seconds 3
    }
}

if (-not $ready) {
    throw "LocalStack failed health check. Run docker compose logs localstack."
}

Write-Host "LocalStack is healthy." -ForegroundColor Green
