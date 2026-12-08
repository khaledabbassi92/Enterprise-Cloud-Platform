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

if ($Mode -eq 'Kubernetes') {
    $LinuxEntryPoint = Join-Path $PSScriptRoot 'start-linux.sh'
    if (-not (Test-Path -LiteralPath $LinuxEntryPoint -PathType Leaf)) {
        throw "Linux startup entrypoint not found: $LinuxEntryPoint"
    }

    $PreviousClusterName = $env:CLUSTER_NAME
    $PreviousSkipBuild = $env:SKIP_BUILD
    $PreviousSkipNetworkTests = $env:SKIP_NETWORK_TESTS

    try {
        $env:CLUSTER_NAME = $ClusterName

        if ($SkipBuild) {
            $env:SKIP_BUILD = '1'
        }
        else {
            Remove-Item Env:SKIP_BUILD -ErrorAction SilentlyContinue
        }

        if ($SkipNetworkTests) {
            $env:SKIP_NETWORK_TESTS = '1'
        }
        else {
            Remove-Item Env:SKIP_NETWORK_TESTS -ErrorAction SilentlyContinue
        }

        Write-Host 'Delegating to the complete Linux deployment and verification pipeline...' -ForegroundColor Cyan
        & bash $LinuxEntryPoint

        if ($LASTEXITCODE -ne 0) {
            throw "Linux deployment and verification pipeline failed with exit code $LASTEXITCODE."
        }
    }
    finally {
        if ($null -eq $PreviousClusterName) { Remove-Item Env:CLUSTER_NAME -ErrorAction SilentlyContinue } else { $env:CLUSTER_NAME = $PreviousClusterName }
        if ($null -eq $PreviousSkipBuild) { Remove-Item Env:SKIP_BUILD -ErrorAction SilentlyContinue } else { $env:SKIP_BUILD = $PreviousSkipBuild }
        if ($null -eq $PreviousSkipNetworkTests) { Remove-Item Env:SKIP_NETWORK_TESTS -ErrorAction SilentlyContinue } else { $env:SKIP_NETWORK_TESTS = $PreviousSkipNetworkTests }
    }

    return
}

# LocalStack and combined modes retain the shared PowerShell lifecycle.
$EntryPoint = Join-Path $PSScriptRoot 'start-windows.ps1'
if (-not (Test-Path -LiteralPath $EntryPoint -PathType Leaf)) {
    throw "Shared startup entrypoint not found: $EntryPoint"
}

Write-Host 'ENTERPRISE CLOUD PLATFORM - LINUX START' -ForegroundColor Cyan
& $EntryPoint @PSBoundParameters
if (-not $?) {
    throw 'Shared platform startup failed.'
}
