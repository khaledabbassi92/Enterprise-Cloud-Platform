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

    $clusters = @(& kind get clusters 2>$null)
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not query kind clusters. Ensure kind and Docker are available.'
    }

    if ($clusters -notcontains $Name) {
        Write-Host "kind cluster '$Name' does not exist; Kubernetes stop skipped." -ForegroundColor Yellow
        return
    }

    $nodes = @(& kind get nodes --name $Name 2>$null | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    if ($LASTEXITCODE -ne 0 -or $nodes.Count -eq 0) {
        throw "Could not enumerate node containers for kind cluster '$Name'."
    }

    $runningNodes = @()
    foreach ($node in $nodes) {
        $running = (& docker inspect --format '{{.State.Running}}' $node 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and $running -eq 'true') {
            $runningNodes += $node
        }
    }

    if ($runningNodes.Count -eq 0) {
        Write-Host "kind cluster '$Name' is already stopped. Persistent data is preserved." -ForegroundColor Yellow
        return
    }

    # Scale workloads down while the API server is reachable. If it is not,
    # stopping the kind containers still stops the cluster without deleting data.
    & kubectl --context "kind-$Name" get nodes | Out-Host
    if ($LASTEXITCODE -eq 0) {
        foreach ($namespace in @('platform', 'secrets')) {
            foreach ($kind in @('deployment', 'statefulset')) {
                & kubectl --context "kind-$Name" scale "$kind" --all --replicas=0 -n $namespace
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed scaling $kind workloads in namespace '$namespace'."
                }
            }
        }
    }
    else {
        Write-Warning 'Kubernetes API is unavailable; stopping node containers directly.'
    }

    foreach ($node in $runningNodes) {
        & docker stop $node | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed stopping kind node container: $node"
        }
    }

    Write-Host "Kubernetes cluster '$Name' stopped. Node containers and PVC data were preserved." -ForegroundColor Green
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
