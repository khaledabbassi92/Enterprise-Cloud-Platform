[CmdletBinding()]
param(
    [ValidateSet('Kubernetes', 'LocalStack', 'All')]
    [string]$Mode = 'Kubernetes',
    [string]$ClusterName = 'enterprise-platform',
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Root = $PSScriptRoot
Set-Location $Root

function Invoke-PlatformScript {
    param(
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Arguments = @{}
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required lifecycle script not found: $Path"
    }

    Write-Host "`n=== $([IO.Path]::GetFileName($Path)) ===" -ForegroundColor Cyan
    & $Path @Arguments

    if (-not $?) {
        throw "Lifecycle step failed: $Path"
    }
}

try {
    Write-Host "ENTERPRISE CLOUD PLATFORM - START" -ForegroundColor Cyan
    Write-Host "Mode: $Mode" -ForegroundColor Gray

    if ($Mode -in @('LocalStack', 'All')) {
        Invoke-PlatformScript -Path (Join-Path $Root 'scripts/start.ps1')
    }

    if ($Mode -in @('Kubernetes', 'All')) {
        $arguments = @{ ClusterName = $ClusterName }
        if ($SkipBuild) { $arguments.SkipBuild = $true }
        if ($SkipNetworkTests) { $arguments.SkipNetworkTests = $true }

        Invoke-PlatformScript -Path (Join-Path $Root 'scripts/start-kubernetes.ps1') -Arguments $arguments
    }

    Write-Host "`nEnterprise Cloud Platform startup completed." -ForegroundColor Green
}
catch {
    Write-Host "`nSTART FAILED: $($_.Exception.Message)" -ForegroundColor Red
    throw
}
