#requires -Version 7.0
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
if (-not $IsLinux) { throw 'start-linux.ps1 must be run on Linux with PowerShell 7 or newer.' }

$Root = $PSScriptRoot
$SharedStart = Join-Path $Root 'start-windows.ps1'
if (-not (Test-Path -LiteralPath $SharedStart -PathType Leaf)) { throw "Shared startup entrypoint not found: $SharedStart" }

function Require-Command {
    param([Parameter(Mandatory)][string]$Name)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) { throw "Required command not found: $Name" }
}

function Invoke-Checked {
    param(
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][string]$Description
    )
    & $Command @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Description failed with exit code $LASTEXITCODE." }
}

Push-Location -LiteralPath $Root
try {
    Write-Host 'ENTERPRISE CLOUD PLATFORM - LINUX START' -ForegroundColor Cyan
    Write-Host "Mode: $Mode" -ForegroundColor Gray

    foreach ($command in @('docker', 'pwsh')) { Require-Command -Name $command }
    Invoke-Checked -Command 'docker' -Arguments @('info') -Description 'Docker Engine check'

    if ($Mode -ne 'Kubernetes') {
        $sharedParameters = @{
            Mode = $Mode
            ClusterName = $ClusterName
        }
        if ($SkipBuild) { $sharedParameters.SkipBuild = $true }
        if ($SkipNetworkTests) { $sharedParameters.SkipNetworkTests = $true }
        & $SharedStart @sharedParameters
        if (-not $?) { throw "Shared $Mode startup failed." }
        return
    }

    foreach ($command in @('kind', 'kubectl', 'openssl', 'python3', 'curl')) { Require-Command -Name $command }
    Invoke-Checked -Command 'kind' -Arguments @('version') -Description 'kind check'
    Invoke-Checked -Command 'kubectl' -Arguments @('version', '--client') -Description 'kubectl check'
    Invoke-Checked -Command 'openssl' -Arguments @('version') -Description 'OpenSSL check'
    Invoke-Checked -Command 'python3' -Arguments @('-m', 'pytest', '--version') -Description 'pytest check'
    Invoke-Checked -Command 'curl' -Arguments @('--version') -Description 'curl check'

    Write-Host "`n[INFO] Compiling the API" -ForegroundColor Cyan
    Invoke-Checked -Command 'python3' -Arguments @('-m', 'compileall', '-q', (Join-Path $Root 'platform/api/app')) -Description 'API compilation'
    Write-Host "`n[INFO] Running repository tests" -ForegroundColor Cyan
    Invoke-Checked -Command 'python3' -Arguments @('-m', 'pytest', '-q', (Join-Path $Root 'tests')) -Description 'Repository tests'

    Write-Host "`n[INFO] Running API tests" -ForegroundColor Cyan
    Push-Location (Join-Path $Root 'platform/api')
    try {
        Invoke-Checked -Command 'python3' -Arguments @('-m', 'pytest', '-q', 'tests') -Description 'Platform API tests'
    } finally { Pop-Location }

    $startupParameters = @{
        Mode = 'Kubernetes'
        ClusterName = $ClusterName
        SkipNetworkTests = $true
    }
    if ($SkipBuild) { $startupParameters.SkipBuild = $true }
    Write-Host "`n[INFO] Provisioning Kubernetes platform" -ForegroundColor Cyan
    & $SharedStart @startupParameters
    if (-not $?) { throw 'Shared Kubernetes provisioning failed.' }

    $context = "kind-$ClusterName"
    Write-Host "`n[INFO] Verifying Calico and storage provisioner" -ForegroundColor Cyan
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'daemonset/calico-node', '-n', 'kube-system', '--timeout=300s') -Description 'Calico node rollout'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'deployment/calico-kube-controllers', '-n', 'kube-system', '--timeout=300s') -Description 'Calico controller rollout'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'deployment/local-path-provisioner', '-n', 'local-path-storage', '--timeout=180s') -Description 'Local-path provisioner rollout'

    Write-Host "`n[INFO] Verifying persistent volume claims" -ForegroundColor Cyan
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'wait', "--for=jsonpath={.status.phase}=Bound", 'pvc/postgres-data-postgres-0', '-n', 'platform', '--timeout=180s') -Description 'PostgreSQL PVC binding'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'wait', "--for=jsonpath={.status.phase}=Bound", 'pvc/data-openbao-0', '-n', 'secrets', '--timeout=180s') -Description 'OpenBao PVC binding'

    if (-not $SkipNetworkTests) {
        Write-Host "`n[INFO] Running live NetworkPolicy enforcement tests" -ForegroundColor Cyan
        & (Join-Path $Root 'scripts/verification/verify-network-policies.ps1')
        if (-not $?) { throw 'NetworkPolicy enforcement verification failed.' }
    } else {
        Write-Host '[INFO] NetworkPolicy enforcement tests explicitly skipped.' -ForegroundColor Yellow
    }

    Write-Host "`n[INFO] Checking API liveness and readiness through HTTPS gateway" -ForegroundColor Cyan
    foreach ($endpoint in @('health/live', 'health/ready')) {
        Invoke-Checked -Command 'curl' -Arguments @('--insecure', '--fail', '--silent', '--show-error', '--retry', '20', '--retry-connrefused', '--retry-delay', '2', '--max-time', '10', "https://localhost:8443/$endpoint") -Description "HTTPS $endpoint check"
        Write-Host ''
    }

    Write-Host "`n[INFO] Verifying final Kubernetes state" -ForegroundColor Cyan
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'wait', '--for=condition=Ready', 'nodes', '--all', '--timeout=180s') -Description 'Kubernetes node readiness'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'deployment/platform-api', '-n', 'platform', '--timeout=180s') -Description 'Platform API rollout'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'deployment/platform-gateway', '-n', 'platform', '--timeout=180s') -Description 'Platform gateway rollout'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'statefulset/postgres', '-n', 'platform', '--timeout=180s') -Description 'PostgreSQL rollout'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'deployment/redis', '-n', 'platform', '--timeout=180s') -Description 'Redis rollout'
    Invoke-Checked -Command 'kubectl' -Arguments @('--context', $context, 'rollout', 'status', 'statefulset/openbao', '-n', 'secrets', '--timeout=180s') -Description 'OpenBao rollout'

    $checks = @(
        @{Title='NODES'; Args=@('--context', $context, 'get', 'nodes', '-o', 'wide')},
        @{Title='CALICO'; Args=@('--context', $context, 'get', 'daemonset', 'calico-node', '-n', 'kube-system')},
        @{Title='STORAGE CLASSES'; Args=@('--context', $context, 'get', 'storageclass')},
        @{Title='PERSISTENT VOLUME CLAIMS'; Args=@('--context', $context, 'get', 'pvc', '-A')},
        @{Title='WORKLOADS'; Args=@('--context', $context, 'get', 'pods', '-A', '-o', 'wide')}
    )
    foreach ($check in $checks) {
        Write-Host "`n===== $($check.Title) =====" -ForegroundColor Cyan
        Invoke-Checked -Command 'kubectl' -Arguments $check.Args -Description "$($check.Title) listing"
    }

    Write-Host "`n[SUCCESS] Deployment and all configured verification stages completed." -ForegroundColor Green
    Write-Host "[INFO] Credentials and OpenBao recovery files remain under: $HOME/.enterprise-platform" -ForegroundColor Gray
}
catch {
    Write-Error "LINUX STARTUP FAILED: $($_.Exception.Message)"
    throw
}
finally { Pop-Location }
