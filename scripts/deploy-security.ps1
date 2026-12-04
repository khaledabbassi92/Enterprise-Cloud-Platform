[CmdletBinding()]
param(
    [string]$ClusterName = "enterprise-platform",
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests
)

$ErrorActionPreference = "Stop"

$Root = Split-Path $PSScriptRoot -Parent
Set-Location $Root

& (Join-Path $PSScriptRoot "apply-security-baseline.ps1") `
    -ClusterName $ClusterName `
    -SkipBuild:$SkipBuild `
    -SkipNetworkTests:$SkipNetworkTests

if ($LASTEXITCODE -ne 0) {
    throw "Security baseline deployment failed."
}