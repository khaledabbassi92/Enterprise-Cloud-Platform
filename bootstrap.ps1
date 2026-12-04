[CmdletBinding()]
param(
    [string]$ClusterName = "enterprise-platform",
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$Root = $PSScriptRoot
Set-Location $Root

$CredentialDir = Join-Path $env:USERPROFILE ".enterprise-platform"
$OpenBaoRecoveryFile = Join-Path $CredentialDir "openbao-init.json"

function Write-Step {
    param([string]$Message)

    Write-Host ""
    Write-Host "==================================================" -ForegroundColor DarkGray
    Write-Host " $Message" -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor DarkGray
}

function Invoke-DeploymentStep {
    param(
        [string]$Name,
        [string]$ScriptPath,
        [string[]]$Arguments = @()
    )

    Write-Step $Name

    if (-not (Test-Path $ScriptPath)) {
        throw "Required script not found: $ScriptPath"
    }

    & $ScriptPath @Arguments

    if ($LASTEXITCODE -ne 0) {
        throw "Step failed: $Name (exit code: $LASTEXITCODE)"
    }
}

try {
    Write-Host ""
    Write-Host "ENTERPRISE CLOUD PLATFORM" -ForegroundColor Cyan
    Write-Host "Automated Kubernetes security platform deployment" -ForegroundColor Gray
    Write-Host "Cluster: $ClusterName" -ForegroundColor Gray

    # 1. Check local machine requirements.
    Invoke-DeploymentStep `
        -Name "Checking prerequisites" `
        -ScriptPath (Join-Path $Root "scripts\check-prerequisites.ps1")

    # 2. Create or reuse the Kind cluster.
    Write-Step "Creating or reusing Kubernetes cluster"

    $CreateClusterScript = Join-Path $Root "scripts\create-cluster.ps1"

    if (-not (Test-Path $CreateClusterScript)) {
        throw "Required script not found: $CreateClusterScript"
    }

    & $CreateClusterScript -ClusterName $ClusterName

    if ($LASTEXITCODE -ne 0) {
        throw "Kubernetes cluster creation failed."
    }

    # 3. Apply the complete security baseline.
    $BaselineScript = Join-Path $Root "scripts\apply-security-baseline.ps1"

    if (-not (Test-Path $BaselineScript)) {
        throw "Required script not found: $BaselineScript"
    }

    Write-Step "Deploying security baseline"

    $BaselineParams = @{ ClusterName = $ClusterName }

    if ($SkipBuild)        { $BaselineParams["SkipBuild"] = $true }
    if ($SkipNetworkTests) { $BaselineParams["SkipNetworkTests"] = $true }

    & $BaselineScript @BaselineParams

    if ($LASTEXITCODE -ne 0) {
        throw "Step failed: Deploying security baseline (exit code: $LASTEXITCODE)"
    }

    # 4. Verify cluster context.
    Write-Step "Verifying Kubernetes deployment"

    kubectl config use-context "kind-$ClusterName"

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to select Kubernetes context."
    }

    kubectl cluster-info

    if ($LASTEXITCODE -ne 0) {
        throw "Kubernetes API is not responding."
    }

    # 5. Verify core workloads.
    Write-Step "Checking workload status"

    kubectl get nodes -o wide

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve Kubernetes nodes."
    }

    kubectl get deployments,statefulsets -n platform

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve platform workloads."
    }

    kubectl get pods -n platform -o wide

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve platform pods."
    }

    # 6. Verify required deployments.
    $RequiredDeployments = @(
        "platform-api",
        "platform-gateway"
    )

    foreach ($Deployment in $RequiredDeployments) {
        kubectl rollout status "deployment/$Deployment" `
            -n platform `
            --timeout=180s

        if ($LASTEXITCODE -ne 0) {
            throw "Deployment is not ready: $Deployment"
        }
    }

    # 7. Print deployment information.
    Write-Step "Deployment completed"

    Write-Host "Platform endpoints:" -ForegroundColor Green
    Write-Host "  HTTPS: https://localhost:8443"
    Write-Host "  HTTP:  http://localhost:8080"

    Write-Host ""
    Write-Host "Credentials:" -ForegroundColor Green
    Write-Host "  Platform credentials: $CredentialDir\platform-credentials.json"
    Write-Host "  OpenBao recovery:     $OpenBaoRecoveryFile"

    Write-Host ""
    Write-Host "Useful commands:" -ForegroundColor Green
    Write-Host "  kubectl get pods -n platform"
    Write-Host "  kubectl get services -n platform"
    Write-Host "  kubectl get networkpolicies -n platform"
    Write-Host "  kubectl logs deployment/platform-api -n platform"

    Write-Host ""
    Write-Host "IMPORTANT: Keep the credentials and OpenBao recovery file secure." -ForegroundColor Yellow

    exit 0
}
catch {
    Write-Host ""
    Write-Host "DEPLOYMENT FAILED" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red

    Write-Host ""
    Write-Host "Inspect the failed step, fix the error, then rerun:" -ForegroundColor Yellow
    Write-Host "  .\bootstrap.ps1 -ClusterName $ClusterName"

    exit 1
}