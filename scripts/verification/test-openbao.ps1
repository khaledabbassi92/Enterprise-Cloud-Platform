$ErrorActionPreference = 'Stop'
$script:LastBaoExitCode = 0

function Invoke-Bao {
    param(
        [Parameter(Mandatory = $true)][string[]]$BaoArgs,
        [string]$Token,
        [switch]$AllowNonZero
    )
    $cmd = @('exec', '-n', 'secrets', 'openbao-0', '--', 'env',
        'BAO_ADDR=https://127.0.0.1:8200',
        'BAO_CACERT=/openbao/tls/tls.crt')
    if ($Token) { $cmd += "BAO_TOKEN=$Token" }
    $cmd += 'bao'
    $cmd += $BaoArgs
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = (& kubectl @cmd 2>&1 | Out-String).Trim()
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    $script:LastBaoExitCode = $LASTEXITCODE
    if ($script:LastBaoExitCode -ne 0 -and -not $AllowNonZero) {
        throw "OpenBao command failed ($($script:LastBaoExitCode)): $output"
    }
    return $output
}

$keyFile = Join-Path (Join-Path $env:USERPROFILE '.enterprise-platform') 'openbao-init.json'
if (-not (Test-Path $keyFile)) { throw "OpenBao recovery file not found: $keyFile" }
$recovery = Get-Content $keyFile -Raw | ConvertFrom-Json
$rootToken = [string]$recovery.root_token
if (-not $rootToken) { throw 'OpenBao root token is missing from the recovery file.' }

$statusText = Invoke-Bao -BaoArgs @('status', '-format=json') -AllowNonZero
$status = $statusText | ConvertFrom-Json
if (-not $status.initialized -or $status.sealed) {
    throw 'OpenBao must be initialized and unsealed before running its smoke test.'
}

$authText = (& kubectl get secret platform-api-openbao-auth -n platform -o json 2>$null | Out-String).Trim()
if (-not $authText) { throw 'Kubernetes Secret platform-api-openbao-auth is missing.' }
$authSecret = $authText | ConvertFrom-Json
$roleId = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($authSecret.data.OPENBAO_ROLE_ID))
$secretId = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($authSecret.data.OPENBAO_SECRET_ID))
if (-not $roleId -or -not $secretId) { throw 'OpenBao AppRole credentials are incomplete.' }

$marker = [guid]::NewGuid().ToString('N')
$apiToken = $null
$testPassed = $false
try {
    Write-Host '[OpenBao] Writing a temporary KV v2 smoke-test value...' -ForegroundColor Cyan
    $null = Invoke-Bao -BaoArgs @('kv', 'put', 'secret/platform/security-pipeline-smoke', "marker=$marker") -Token $rootToken

    Write-Host '[OpenBao] Authenticating with the API AppRole...' -ForegroundColor Cyan
    $loginText = Invoke-Bao -BaoArgs @(
        'write', '-format=json', 'auth/approle/login',
        "role_id=$roleId", "secret_id=$secretId"
    )
    $apiToken = [string](($loginText | ConvertFrom-Json).auth.client_token)
    if (-not $apiToken) { throw 'OpenBao AppRole login did not return a client token.' }

    Write-Host '[OpenBao] Verifying AppRole can read the runtime secret...' -ForegroundColor Cyan
    $databaseUrl = Invoke-Bao -BaoArgs @('kv', 'get', '-field=DATABASE_URL', 'secret/platform/runtime') -Token $apiToken
    if (-not $databaseUrl.Trim()) { throw 'AppRole could not read the platform runtime secret.' }

    Write-Host '[OpenBao] Verifying AppRole can read its permitted KV path...' -ForegroundColor Cyan
    $readValue = Invoke-Bao -BaoArgs @('kv', 'get', '-field=marker', 'secret/platform/security-pipeline-smoke') -Token $apiToken
    if ($readValue.Trim() -ne $marker) { throw 'AppRole did not read back the expected smoke-test value.' }

    Write-Host '[OpenBao] Verifying AppRole cannot write...' -ForegroundColor Cyan
    $null = Invoke-Bao -BaoArgs @('kv', 'put', 'secret/platform/security-pipeline-smoke', 'unauthorized=true') -Token $apiToken -AllowNonZero
    if ($script:LastBaoExitCode -eq 0) {
        throw 'The platform-api policy unexpectedly allowed a write operation.'
    }
    $testPassed = $true
    Write-Host 'OpenBao TLS, unseal, KV v2, AppRole login, secret read and write denial: PASS' -ForegroundColor Green
}
finally {
    if ($apiToken) {
        $null = Invoke-Bao -BaoArgs @('token', 'revoke', '-self') -Token $apiToken -AllowNonZero
    }
    $null = Invoke-Bao -BaoArgs @('kv', 'delete', 'secret/platform/security-pipeline-smoke') -Token $rootToken -AllowNonZero
}

if (-not $testPassed) { throw 'OpenBao smoke test did not complete.' }
