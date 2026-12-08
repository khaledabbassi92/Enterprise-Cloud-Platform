
[CmdletBinding()]
param(
    [string]$ClusterName = "enterprise-platform",
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Set-Location $Root

$CredentialDir = Join-Path $HOME ".enterprise-platform"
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
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$ScriptPath,

        [hashtable]$Arguments = @{}
    )

    Write-Step $Name

    if (-not (Test-Path $ScriptPath)) {
        throw "Required script not found: $ScriptPath"
    }

    & $ScriptPath @Arguments

    if (-not $?) {
        throw "Step failed: $Name"
    }
}

try {
    Write-Host ""
    Write-Host "ENTERPRISE CLOUD PLATFORM" -ForegroundColor Cyan
    Write-Host "Automated Kubernetes security platform deployment" -ForegroundColor Gray
    Write-Host "Cluster: $ClusterName" -ForegroundColor Gray

    # 1. Check prerequisites.
    Invoke-DeploymentStep `
        -Name "Checking prerequisites" `
        -ScriptPath (Join-Path $Root "scripts/kubernetes/check-prerequisites.ps1")

    # Resume existing kind node containers when the platform was stopped.
    $ExistingNodes = @(& docker ps -a --filter "label=io.x-k8s.kind.cluster=$ClusterName" --format "{{.Names}}" 2>$null)
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not inspect existing kind node containers.'
    }
    if ($ExistingNodes.Count -gt 0) {
        foreach ($Node in $ExistingNodes) {
            $Node = "$Node".Trim()
            if (-not $Node) { continue }
            $NodeState = (& docker inspect --format '{{.State.Running}}' $Node 2>$null | Out-String).Trim()
            if ($LASTEXITCODE -ne 0) {
                throw "Could not inspect existing kind node container: $Node"
            }
            if ($NodeState -eq 'false') {
                & docker start $Node | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    throw "Could not start existing kind node container: $Node"
                }
            }
        }
    }

    # Wait for the API only. This Kind profile sets disableDefaultCNI=true,
    # so nodes are expected to remain NotReady until Calico is installed.
    if ($ExistingNodes.Count -gt 0) {
        Write-Step "Waiting for the existing Kubernetes API to recover"
        $apiReady = $false
        for ($attempt = 0; $attempt -lt 90; $attempt++) {
            & kubectl --context "kind-$ClusterName" cluster-info 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $apiReady = $true
                break
            }
            Start-Sleep -Seconds 2
        }
        if (-not $apiReady) {
            throw "The existing Kubernetes API did not recover within 180 seconds."
        }
    }

    # 2. Create or reuse Kubernetes cluster.
    Write-Step "Creating or reusing Kubernetes cluster"

    $CreateClusterScript = Join-Path $Root "scripts/kubernetes/create-cluster.ps1"

    if (-not (Test-Path $CreateClusterScript)) {
        throw "Required script not found: $CreateClusterScript"
    }

    & $CreateClusterScript -ClusterName $ClusterName

    if ($LASTEXITCODE -ne 0) {
        throw "Kubernetes cluster creation failed."
    }

    # Confirm API availability, but do not wait for node readiness here.
    # install-calico.ps1 installs the CNI and then waits for all nodes to become Ready.
    Write-Step "Verifying Kubernetes API before CNI installation"
    & kubectl --context "kind-$ClusterName" cluster-info
    if ($LASTEXITCODE -ne 0) {
        throw "Kubernetes API is not responding."
    }

    # 3. Apply security baseline (Calico is installed before node readiness).
    $BaselineScript = Join-Path $Root "scripts/kubernetes/apply-security-baseline.ps1"

    $BaselineArguments = @{
        ClusterName = $ClusterName
    }

    if ($SkipBuild) {
        $BaselineArguments.SkipBuild = $true
    }

    if ($SkipNetworkTests) {
        $BaselineArguments.SkipNetworkTests = $true
    }

    Invoke-DeploymentStep `
        -Name "Deploying security baseline" `
        -ScriptPath $BaselineScript `
        -Arguments $BaselineArguments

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

    # 5. Verify workloads.
    Write-Step "Checking workload status"

    kubectl get nodes -o wide

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve Kubernetes nodes."
    }

    kubectl get deployments,statefulsets -n platform

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve platform workloads."
    }

    # 6. Final deployment status.
    Write-Step "DEPLOYMENT COMPLETE"

    Write-Host "Enterprise Cloud Platform deployed successfully." -ForegroundColor Green
    Write-Host "Cluster: $ClusterName" -ForegroundColor Green
    Write-Host "Context: kind-$ClusterName" -ForegroundColor Green
}
catch {
    Write-Host ""
    Write-Host "DEPLOYMENT FAILED" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host ""
    Write-Host "Inspect the failed step, fix the error, then rerun:" -ForegroundColor Yellow
    Write-Host "  .\start.ps1 -Mode Kubernetes -ClusterName $ClusterName"
    throw
}
