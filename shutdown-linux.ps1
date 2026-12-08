[CmdletBinding()]
param(
    [ValidateSet('Kubernetes', 'LocalStack', 'All')]
    [string]$Mode = 'Kubernetes',
    [string]$ClusterName = 'enterprise-platform'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsLinux) {
    throw 'shutdown-linux.ps1 must be run on Linux with PowerShell 7 or newer.'
}

$EntryPoint = Join-Path $PSScriptRoot 'shutdown.ps1'
if (-not (Test-Path -LiteralPath $EntryPoint -PathType Leaf)) {
    throw "Shared shutdown entrypoint not found: $EntryPoint"
}

Write-Host 'ENTERPRISE CLOUD PLATFORM - LINUX SHUTDOWN' -ForegroundColor Cyan
& $EntryPoint @PSBoundParameters
if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
    throw "Platform shutdown failed with exit code $LASTEXITCODE."
}
