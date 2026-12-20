# Shared PowerShell helpers for Enterprise Cloud Platform lifecycle & verification scripts.
Set-StrictMode -Version Latest

function Get-PlatformConfig {
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot
    )
    $configPath = Join-Path $RepoRoot 'config/platform.json'
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw "Platform configuration not found: $configPath"
    }
    return (Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json)
}

function Test-RequiredCommand {
    param(
        [Parameter(Mandatory)]
        [string]$Name,
        [switch]$ShowSource
    )
    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if (-not $command) {
        throw "Required command '$Name' was not found in PATH."
    }
    if ($ShowSource) {
        Write-Host "  [OK] $Name : $($command.Source)" -ForegroundColor Green
    }
}

function Test-DockerEngine {
    & docker info --format '{{.ServerVersion}}' 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker is installed but the Docker engine is unavailable. Start Docker and retry.'
    }
}

function Invoke-PlatformScript {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [hashtable]$Arguments = @{}
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required lifecycle component not found: $Path"
    }
    Write-Host "`n=== $([IO.Path]::GetFileName($Path)) ===" -ForegroundColor Cyan
    & $Path @Arguments
    if (-not $?) {
        throw "Lifecycle component failed: $Path"
    }
}

function Invoke-KubectlChecked {
    param(
        [Parameter(ValueFromRemainingArguments)]
        [string[]]$Arguments
    )
    & kubectl @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "kubectl command failed: $($Arguments -join ' ')"
    }
}

function Invoke-BaoCommand {
    param(
        [Parameter(Mandatory)]
        [string[]]$BaoArgs,
        [string]$Namespace = 'secrets',
        [string]$Pod = 'openbao-0',
        [string]$Container = 'openbao',
        [string]$Token,
        [switch]$AllowNonZero
    )
    $cmd = @(
        'exec', '-n', $Namespace, $Pod, '-c', $Container, '--', 'env',
        'BAO_ADDR=https://127.0.0.1:8200',
        'BAO_CACERT=/openbao/tls/tls.crt'
    )
    if ($Token) {
        $cmd += "BAO_TOKEN=$Token"
    }
    $cmd += 'bao'
    $cmd += $BaoArgs

    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = (& kubectl @cmd 2>&1 | Out-String).Trim()
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0 -and -not $AllowNonZero) {
        throw "OpenBao command failed ($exitCode): $output"
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = $output
    }
}

Export-ModuleMember -Function @(
    'Get-PlatformConfig',
    'Test-RequiredCommand',
    'Test-DockerEngine',
    'Invoke-PlatformScript',
    'Invoke-KubectlChecked',
    'Invoke-BaoCommand'
)
