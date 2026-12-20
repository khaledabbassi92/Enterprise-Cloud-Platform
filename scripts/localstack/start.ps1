$ErrorActionPreference = "Stop"
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Set-Location $root

Write-Host "Starting Enterprise Cloud Platform..." -ForegroundColor Cyan
docker compose up -d localstack
if ($LASTEXITCODE -ne 0) { throw "Failed to start LocalStack." }

python scripts/localstack/wait_for_localstack.py
if ($LASTEXITCODE -ne 0) { throw "LocalStack health check failed." }

terraform -chdir=infrastructure/terraform init -input=false
if ($LASTEXITCODE -ne 0) { throw "Terraform init failed." }

terraform -chdir=infrastructure/terraform apply -auto-approve -input=false
if ($LASTEXITCODE -ne 0) { throw "Terraform apply failed." }

docker compose up -d --build api
if ($LASTEXITCODE -ne 0) { throw "API startup failed." }

Write-Host "Platform started. API: http://localhost:8000/docs" -ForegroundColor Green
