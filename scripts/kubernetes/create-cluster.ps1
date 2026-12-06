[CmdletBinding()]
param(
    [string]$ClusterName = "enterprise-platform"
)

$ErrorActionPreference = "Stop"

$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Config = Join-Path $Root "kubernetes\config\kind-config.yaml"

try {
    Write-Host "`n[1/4] Checking existing clusters..." -ForegroundColor Cyan

    # Query Kind without treating stderr output or an empty cluster list as fatal.
    $ExistingClusters = @()
    $PreviousErrorActionPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = "Continue"
        $Output = @(& kind get clusters 2>&1)
        $KindExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $PreviousErrorActionPreference
    }

    $Lines = @(
        $Output |
        ForEach-Object { "$_".Trim() } |
        Where-Object { $_ }
    )

    if ($KindExitCode -eq 0) {
        $ExistingClusters = @(
            $Lines | Where-Object { $_ -ne "No kind clusters found." }
        )
    }
    elseif ($Lines -notcontains "No kind clusters found.") {
        throw "Failed to list kind clusters: $($Lines -join ' ')"
    }

    if ($ExistingClusters -contains $ClusterName) {
        Write-Host "Cluster '$ClusterName' already exists." -ForegroundColor Green
    }
    else {
        Write-Host "Cluster '$ClusterName' not found. Creating it..." -ForegroundColor Yellow

        if (-not (Test-Path $Config)) {
            throw "Kind configuration not found: $Config"
        }

        & kind create cluster `
            --name $ClusterName `
            --config $Config `
            --wait 5m

        if ($LASTEXITCODE -ne 0) {
            throw "Kind cluster creation failed with exit code $LASTEXITCODE."
        }

        Write-Host "Cluster created successfully." -ForegroundColor Green
    }

    Write-Host "`n[2/4] Selecting Kubernetes context..." -ForegroundColor Cyan

    & kubectl config use-context "kind-$ClusterName"

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to select Kubernetes context."
    }

    Write-Host "`n[3/4] Verifying cluster..." -ForegroundColor Cyan

    & kubectl cluster-info

    if ($LASTEXITCODE -ne 0) {
        throw "Cluster is not responding."
    }

    Write-Host "`n[4/4] Checking nodes..." -ForegroundColor Cyan

    & kubectl get nodes

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve Kubernetes nodes."
    }

    Write-Host "`nCLUSTER SETUP COMPLETE" -ForegroundColor Green
}
catch {
    Write-Host "`nCLUSTER SETUP FAILED" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    throw
}