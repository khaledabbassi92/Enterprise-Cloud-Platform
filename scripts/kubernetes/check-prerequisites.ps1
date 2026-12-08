
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

function Test-Command {
    param([Parameter(Mandatory)][string]$Name)

    $command = Get-Command $Name -ErrorAction SilentlyContinue

    if (-not $command) {
        throw "Required command '$Name' was not found. Install it and reopen PowerShell."
    }

    Write-Host "  [OK] $Name : $($command.Source)" -ForegroundColor Green
}

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host " ENTERPRISE CLOUD PLATFORM PREREQUISITES" -ForegroundColor Cyan
Write-Host "========================================`n" -ForegroundColor Cyan

# PowerShell version
if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw "PowerShell 7 or newer is required for the cross-platform lifecycle scripts."
}

Write-Host "  [OK] PowerShell $($PSVersionTable.PSVersion)" -ForegroundColor Green

# Required executables
$requiredCommands = @(
    'docker',
    'kind',
    'kubectl',
    'openssl'
)

foreach ($name in $requiredCommands) {
    Test-Command -Name $name
}

# Docker daemon
Write-Host "`nChecking Docker daemon..." -ForegroundColor Cyan

& docker info --format '{{.ServerVersion}}' 2>$null | Out-Null

if ($LASTEXITCODE -ne 0) {
    throw @"
Docker is installed but its daemon is unavailable.

Start Docker Desktop, wait until its engine is running, then execute:
    the appropriate start entry point for your operating system
"@
}

$dockerVersion = (& docker version --format '{{.Server.Version}}' 2>$null | Out-String).Trim()

if ($LASTEXITCODE -ne 0 -or -not $dockerVersion) {
    throw "Could not determine Docker server version."
}

Write-Host "  [OK] Docker Engine $dockerVersion" -ForegroundColor Green

# Kind version
$kindVersion = (& kind version 2>&1 | Out-String).Trim()

if ($LASTEXITCODE -ne 0) {
    throw "Kind version check failed."
}

Write-Host "  [OK] $kindVersion" -ForegroundColor Green

# kubectl version
$kubectlVersion = (& kubectl version --client 2>&1 | Out-String).Trim()

if ($LASTEXITCODE -ne 0) {
    throw "kubectl version check failed."
}

Write-Host "  [OK] kubectl is available." -ForegroundColor Green

# OpenSSL version
$opensslVersion = (& openssl version 2>&1 | Out-String).Trim()

if ($LASTEXITCODE -ne 0) {
    throw "OpenSSL is unavailable."
}

Write-Host "  [OK] $opensslVersion" -ForegroundColor Green

# Repository configuration
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$kindConfig = Join-Path $root 'kubernetes/config/kind-config.yaml'

if (-not (Test-Path $kindConfig)) {
    throw "Kind configuration not found: $kindConfig"
}

$configText = Get-Content $kindConfig -Raw

if ($configText -notmatch 'disableDefaultCNI:\s*true') {
    throw @"
The Kind configuration must disable the default CNI.
Calico is responsible for network policy enforcement.

Expected in kubernetes/config/kind-config.yaml:
    networking:
      disableDefaultCNI: true
"@
}

Write-Host "  [OK] Kind configuration exists and disables the default CNI." -ForegroundColor Green

# Current user credential directory
$credentialDir = Join-Path $HOME '.enterprise-platform'

if (-not (Test-Path $credentialDir)) {
    New-Item -ItemType Directory -Path $credentialDir -Force | Out-Null
}

Write-Host "  [OK] Credential directory: $credentialDir" -ForegroundColor Green

Write-Host "`nAll prerequisite checks passed." -ForegroundColor Green
