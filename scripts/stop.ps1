$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

docker compose down
if ($LASTEXITCODE -ne 0) { throw "Failed to stop platform." }
Write-Host "Enterprise Cloud Platform stopped."
