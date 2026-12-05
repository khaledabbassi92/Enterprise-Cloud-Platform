[CmdletBinding()]
param(
    [ValidateSet('Kubernetes', 'LocalStack', 'All')]
    [string]$Mode = 'All',
    [string]$ClusterName = 'enterprise-platform'
)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
Set-Location $Root

function Stop-KubernetesPlatform {
    param([string]$Name)

    $context = "kind-$Name"
    $clusters = @(& kind get clusters 2>$null)
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not query kind clusters. Ensure kind and Docker are available.'
    }

    if ($clusters -notcontains $Name) {
        Write-Host "kind cluster '$Name' does not exist; Kubernetes stop skipped." -ForegroundColor Yellow
        return
    }

    & kubectl --context $context get nodes | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "Kubernetes cluster '$context' is not reachable."
    }

    foreach ($namespace in @('platform', 'secrets')) {
        foreach ($kind in @('deployment', 'statefulset')) {
            & kubectl --context $context scale "$kind" --all --replicas=0 -n $namespace
            if ($LASTEXITCODE -ne 0) {
                throw "Failed scaling $kind workloads in namespace '$namespace'."
            }
        }
    }

    Write-Host "Kubernetes workloads stopped. Cluster and PVC data were preserved." -ForegroundColor Green
}

function Stop-LocalStackPlatform {
    $scriptPath = Join-Path $Root 'scripts/stop.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw "LocalStack shutdown script not found: $scriptPath"
    }

    & $scriptPath
    if (-not $?) {
        throw 'LocalStack shutdown failed.'
    }
}

try {
    Write-Host "ENTERPRISE CLOUD PLATFORM - STOP" -ForegroundColor Cyan
    Write-Host "Mode: $Mode" -ForegroundColor Gray

    if ($Mode -in @('Kubernetes', 'All')) {
        Stop-KubernetesPlatform -Name $ClusterName
    }

    if ($Mode -in @('LocalStack', 'All')) {
        Stop-LocalStackPlatform
    }

    Write-Host "`nRequested platform components stopped. Persistent data was not removed." -ForegroundColor Green
}
catch {
    Write-Host "`nSTOP FAILED: $($_.Exception.Message)" -ForegroundColor Red
    throw
}
