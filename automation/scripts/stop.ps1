[CmdletBinding()]
param([switch]$RemoveData)

$ErrorActionPreference = "Stop"
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))
Set-Location $root

if ($RemoveData) {
    docker compose -f infrastructure/docker/compose.yaml down -v
} else {
    docker compose -f infrastructure/docker/compose.yaml down
}
if ($LASTEXITCODE -ne 0) { throw "Docker Compose shutdown failed." }
