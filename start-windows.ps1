[CmdletBinding()]
param(
    [ValidateSet('Kubernetes', 'LocalStack', 'All')]
    [string]$Mode = 'Kubernetes',
    [string]$ClusterName = 'enterprise-platform',
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests,
    [switch]$RunTests
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = $PSScriptRoot
$PythonCmd = Get-Command python -ErrorAction SilentlyContinue
$PythonExe = $null
$PythonPrefix = @()

if ($PythonCmd) {
    $PythonExe = $PythonCmd.Source
} else {
    $PyLauncher = Get-Command py -ErrorAction SilentlyContinue
    if ($PyLauncher) {
        $PythonExe = $PyLauncher.Source
        $PythonPrefix = @('-3')
    } else {
        throw 'Python 3 is required to run the platform orchestrator.'
    }
}

$env:PYTHONPATH = if ($env:PYTHONPATH) {
    "$(Join-Path $Root 'scripts');$($env:PYTHONPATH)"
} else {
    Join-Path $Root 'scripts'
}

$ArgsList = $PythonPrefix + @(
    '-m', 'platform_ctl',
    'start',
    '--mode', $Mode.ToLowerInvariant(),
    '--cluster-name', $ClusterName
)
if ($SkipBuild) { $ArgsList += '--skip-build' }
if ($SkipNetworkTests) { $ArgsList += '--skip-network-tests' }
if ($RunTests) { $ArgsList += '--run-tests' }

& $PythonExe @ArgsList
if ($LASTEXITCODE -ne 0) {
    throw "Platform startup failed with exit code $LASTEXITCODE."
}
