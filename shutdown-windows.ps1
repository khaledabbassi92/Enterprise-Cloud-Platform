[CmdletBinding()]
param(
    [ValidateSet('Kubernetes', 'LocalStack', 'All')]
    [string]$Mode = 'Kubernetes',
    [string]$ClusterName = 'enterprise-platform'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot

function Stop-KubernetesPlatform {
    param([Parameter(Mandatory)][string]$Name)

    $nodes = @(
        & docker ps -a --filter "label=io.x-k8s.kind.cluster=$Name" --format "{{.Names}}" 2>$null |
            ForEach-Object { "$_".Trim() } |
            Where-Object { $_ }
    )
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect Docker containers. Ensure Docker is available.' }
    if ($nodes.Count -eq 0) {
        Write-Host "kind cluster '$Name' does not exist; Kubernetes shutdown skipped." -ForegroundColor Yellow
        return
    }

    $runningNodes = @()
    foreach ($node in $nodes) {
        $running = (& docker inspect --format '{{.State.Running}}' $node 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { throw "Could not inspect kind node container: $node" }
        if ($running -eq 'true') { $runningNodes += $node }
    }
    if ($runningNodes.Count -eq 0) {
        Write-Host "kind cluster '$Name' is already shut down. Persistent data is preserved." -ForegroundColor Yellow
        return
    }

    Write-Host "Checking Kubernetes API for cluster '$Name'..." -ForegroundColor Cyan
    & kubectl --context "kind-$Name" get nodes | Out-Host
    if ($LASTEXITCODE -eq 0) {
        foreach ($namespace in @('platform', 'secrets')) {
            foreach ($kind in @('deployment', 'statefulset')) {
                # An empty resource type is normal (for example, no Deployments in secrets).
                $resources = @(
                    & kubectl --context "kind-$Name" get $kind -n $namespace -o name 2>$null
                )
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed listing $kind resources in namespace '$namespace'."
                }
                if ($resources.Count -eq 0) {
                    Write-Host "No $kind resources in namespace '$namespace'; skipping." -ForegroundColor Gray
                    continue
                }

                & kubectl --context "kind-$Name" scale "$kind" --all --replicas=0 -n $namespace
                if ($LASTEXITCODE -ne 0) {
                    throw "Failed scaling $kind workloads in namespace '$namespace'."
                }
            }

            $pods = @(
                & kubectl --context "kind-$Name" get pods -n $namespace -o name 2>$null
            )
            if ($LASTEXITCODE -ne 0) { throw "Could not inspect pods in namespace '$namespace'." }
            if ($pods.Count -gt 0) {
                & kubectl --context "kind-$Name" wait --for=delete pod --all -n $namespace --timeout=120s
                if ($LASTEXITCODE -ne 0) { throw "Workloads in namespace '$namespace' did not terminate cleanly." }
            }
        }
    } else {
        Write-Warning 'Kubernetes API is unavailable; stopping node containers directly.'
    }

    foreach ($node in $runningNodes) {
        & docker stop $node | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Failed stopping kind node container: $node" }
    }
    Write-Host "Kubernetes cluster '$Name' is shut down. Node containers and PVC data were preserved." -ForegroundColor Green
}

function Stop-LocalStackPlatform {
    $scriptPath = Join-Path $Root 'scripts/localstack/shutdown.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw "LocalStack shutdown component not found: $scriptPath" }
    & $scriptPath
    if (-not $?) { throw 'LocalStack shutdown failed.' }
}

Push-Location -LiteralPath $Root
try {
    Write-Host 'ENTERPRISE CLOUD PLATFORM - SHUTDOWN' -ForegroundColor Cyan
    Write-Host "Mode: $Mode" -ForegroundColor Gray
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw "Required command 'docker' was not found in PATH." }
    & docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Docker engine is unavailable. Start the Docker Engine service and retry.' }

    if ($Mode -in @('Kubernetes', 'All')) {
        if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) { throw "Required command 'kubectl' was not found in PATH." }
        Stop-KubernetesPlatform -Name $ClusterName
    }
    if ($Mode -in @('LocalStack', 'All')) {
        & docker compose version | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Docker Compose v2 is required to shut down LocalStack mode.' }
        Stop-LocalStackPlatform
    }
    Write-Host "`nPlatform shutdown completed. Persistent volumes and credentials were preserved." -ForegroundColor Green
}
catch {
    Write-Error "SHUTDOWN FAILED: $($_.Exception.Message)"
    throw
}
finally { Pop-Location }
