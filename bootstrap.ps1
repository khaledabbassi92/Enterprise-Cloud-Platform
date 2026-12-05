[CmdletBinding()]
param(
    [string]$ClusterName = 'enterprise-platform',
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests
)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$StartScript = Join-Path $Root 'start.ps1'

if (-not (Test-Path -LiteralPath $StartScript -PathType Leaf)) {
    throw "Central start script not found: $StartScript"
}

& $StartScript -Mode Kubernetes -ClusterName $ClusterName -SkipBuild:$SkipBuild -SkipNetworkTests:$SkipNetworkTests
if (-not $?) {
    throw 'Kubernetes platform startup failed.'
}
