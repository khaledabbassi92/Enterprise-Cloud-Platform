[CmdletBinding()]
param([switch]$ApplyTerraform)

$ErrorActionPreference = "Stop"
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
Set-Location $root

if (-not (Test-Path ".env")) {
    Copy-Item ".env.example" ".env"
    Write-Host "Created .env from .env.example."
}

docker compose -f infrastructure/docker/compose.yaml up -d
if ($LASTEXITCODE -ne 0) { throw "Docker Compose failed." }

& "$PSScriptRoot\wait-for-localstack.ps1"
if ($ApplyTerraform) {
    terraform -chdir=infrastructure/terraform init
    if ($LASTEXITCODE -ne 0) { throw "Terraform init failed." }
    terraform -chdir=infrastructure/terraform validate
    if ($LASTEXITCODE -ne 0) { throw "Terraform validate failed." }
    terraform -chdir=infrastructure/terraform apply -auto-approve
    if ($LASTEXITCODE -ne 0) { throw "Terraform apply failed." }
    & "$PSScriptRoot\validate-foundation.ps1"
}
