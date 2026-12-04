
[CmdletBinding()]
param(
    [string]$ClusterName = "enterprise-platform"
)

$ErrorActionPreference = "Stop"

$Root = Split-Path $PSScriptRoot -Parent
$Config = Join-Path $Root "kubernetes\config\kind-config.yaml"

try {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host " KUBERNETES CLUSTER SETUP"
    Write-Host "========================================`n"

    if (-not (Test-Path $Config)) {
        throw "Kind configuration not found: $Config"
    }

    # Check existing clusters. An empty result is normal on a fresh machine.
    $ExistingClusters = @(kind get clusters 2>$null)

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to query Kind clusters."
    }

    if ($ExistingClusters -contains $ClusterName) {
        Write-Host "[OK] Cluster '$ClusterName' already exists." -ForegroundColor Green
    }
    else {
        Write-Host "[INFO] No existing '$ClusterName' cluster. Creating it..." -ForegroundColor Yellow

        kind create cluster `
            --name $ClusterName `
            --config $Config `
            --wait 5m

        if ($LASTEXITCODE -ne 0) {
            throw "Kind cluster creation failed."
        }

        Write-Host "[OK] Cluster created." -ForegroundColor Green
    }

    # Select the cluster context.
    kubectl config use-context "kind-$ClusterName"

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to select Kubernetes context."
    }

    # Wait for Kubernetes API, not node readiness.
    # With disableDefaultCNI=true, nodes may remain NotReady until Calico is installed.
    $ApiReady = $false

    for ($i = 1; $i -le 30; $i++) {
        kubectl cluster-info *> $null

        if ($LASTEXITCODE -eq 0) {
            $ApiReady = $true
            break
        }

        Start-Sleep -Seconds 5
    }

    if (-not $ApiReady) {
        throw "Kubernetes API did not become available."
    }

    Write-Host "[OK] Kubernetes API is responding." -ForegroundColor Green

    Write-Host "`nCluster nodes:"
    kubectl get nodes -o wide

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve cluster nodes."
    }

    Write-Host "`n[OK] Cluster setup completed." -ForegroundColor Green
    exit 0
}
catch {
    Write-Host "`nCLUSTER SETUP FAILED" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
