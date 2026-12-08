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

if (-not $IsLinux) {
    throw 'start-linux.ps1 must be run on Linux with PowerShell 7 or newer.'
}

$EntryPoint = Join-Path $PSScriptRoot 'start.ps1'
if (-not (Test-Path -LiteralPath $EntryPoint -PathType Leaf)) {
    throw "Shared startup entrypoint not found: $EntryPoint"
}

Write-Host 'ENTERPRISE CLOUD PLATFORM - LINUX START' -ForegroundColor Cyan
& $EntryPoint @PSBoundParameters
if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
    throw "Platform startup failed with exit code $LASTEXITCODE."
}
