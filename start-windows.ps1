[CmdletBinding()]
param(
    [ValidateSet('Kubernetes', 'LocalStack', 'All')]
    [string]$Mode = 'Kubernetes',
    [string]$ClusterName = 'enterprise-platform',
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Root = $PSScriptRoot

function Test-RequiredCommand {
    param([Parameter(Mandatory)][string]$Name)

    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Required command '$Name' was not found in PATH."
    }
}

function Test-DockerEngine {
    & docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker is installed but the Docker engine is unavailable. Start the Docker Engine service and retry.'
    }

}

function Test-DockerCompose {
    & docker compose version | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker Compose v2 is required for LocalStack mode. Install or enable the Docker Compose plugin.'
    }
}

function Invoke-PlatformScript {
    param(
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Arguments = @{}
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required lifecycle component not found: $Path"
    }

    Write-Host "`n=== $([IO.Path]::GetFileName($Path)) ===" -ForegroundColor Cyan
    & $Path @Arguments

    if (-not $?) {
        throw "Lifecycle component failed: $Path"
    }
}

Push-Location -LiteralPath $Root
try {
    Write-Host 'ENTERPRISE CLOUD PLATFORM - START' -ForegroundColor Cyan
    Write-Host "Mode: $Mode" -ForegroundColor Gray

    # Validate the complete toolchain before changing system state.
    Test-RequiredCommand -Name 'docker'
    Test-DockerEngine

    if ($Mode -in @('LocalStack', 'All')) {
        Test-DockerCompose
        Test-RequiredCommand -Name 'python'
        Test-RequiredCommand -Name 'terraform'
    }

    if ($Mode -in @('Kubernetes', 'All')) {
        Test-RequiredCommand -Name 'kind'
        Test-RequiredCommand -Name 'kubectl'
        Test-RequiredCommand -Name 'openssl'
    }

    if ($Mode -in @('LocalStack', 'All')) {
        Invoke-PlatformScript -Path (Join-Path $Root 'scripts/localstack/start.ps1')
    }

    if ($Mode -in @('Kubernetes', 'All')) {
        $arguments = @{ ClusterName = $ClusterName }
        if ($SkipBuild) { $arguments.SkipBuild = $true }
        if ($SkipNetworkTests) { $arguments.SkipNetworkTests = $true }

        Invoke-PlatformScript -Path (Join-Path $Root 'scripts/kubernetes/start.ps1') -Arguments $arguments
    }

    Write-Host "`nEnterprise Cloud Platform startup completed successfully." -ForegroundColor Green
}
catch {
    Write-Error "START FAILED: $($_.Exception.Message)"
    throw
}
finally {
    Pop-Location
}
