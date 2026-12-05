
[CmdletBinding()]
param(
    [string]$ClusterName = 'enterprise-platform',
    [switch]$SkipBuild,
    [switch]$SkipNetworkTests
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

function New-RandomSecret {
    param([int]$Bytes = 48)

    $buffer = New-Object byte[] $Bytes
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()

    try {
        $rng.GetBytes($buffer)
    }
    finally {
        $rng.Dispose()
    }

    return [Convert]::ToBase64String($buffer).
        TrimEnd('=').
        Replace('+', '-').
        Replace('/', '_')
}

function Get-ExistingSecretValue {
    param(
        [string]$Namespace,
        [string]$Name,
        [string]$Key
    )

    $result = & kubectl get secret $Name `
        -n $Namespace `
        --ignore-not-found=true `
        -o json 2>$null

    if ($LASTEXITCODE -ne 0) {
        throw "Failed querying Secret $Namespace/$Name"
    }

    $jsonText = ($result | Out-String).Trim()

    if ([string]::IsNullOrWhiteSpace($jsonText)) {
        return $null
    }

    try {
        $secret = $jsonText | ConvertFrom-Json
        $encoded = $secret.data.$Key

        if (-not $encoded) {
            return $null
        }

        return [Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String($encoded)
        )
    }
    catch {
        throw "Could not read key '$Key' from Secret $Namespace/$Name. $($_.Exception.Message)"
    }
}

function Apply-Secret {
    param(
        [string]$Name,
        [string]$Namespace,
        [hashtable]$Values
    )

    # Never place secret values in kubectl command-line arguments.
    # Kubernetes accepts base64-encoded Secret data from stdin.
    $lines = @(
        'apiVersion: v1',
        'kind: Secret',
        'metadata:',
        "  name: $Name",
        "  namespace: $Namespace",
        'type: Opaque',
        'data:'
    )

    foreach ($key in ($Values.Keys | Sort-Object)) {
        $plainText = [string]$Values[$key]
        $encoded = [Convert]::ToBase64String(
            [Text.Encoding]::UTF8.GetBytes($plainText)
        )
        $lines += "  ${key}: $encoded"
    }

    $manifest = $lines -join "`n"
    $manifest | & kubectl apply -f - | Out-Host

    if ($LASTEXITCODE -ne 0) {
        throw "Could not apply Secret $Namespace/$Name."
    }
}

function Invoke-ScriptChecked {
    param(
        [string]$Path,
        [hashtable]$Arguments = @{}
    )

    & $Path @Arguments

    if (-not $?) {
        throw "Script execution failed: $Path"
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

# --------------------------------------------------
# 1. Validate Kubernetes context
# --------------------------------------------------

$context = (& kubectl config current-context 2>$null | Out-String).Trim()

if ($LASTEXITCODE -ne 0) {
    throw 'Could not determine current kubectl context.'
}

if ($context -ne "kind-$ClusterName") {
    throw "Current kubectl context is '$context'. Select kind-$ClusterName before deploying."
}

Write-Host '[1/9] Installing Calico and persistent local storage...' -ForegroundColor Cyan

Invoke-ScriptChecked '.\scripts\install-calico.ps1' @{
    ClusterName = $ClusterName
}

Invoke-ScriptChecked '.\scripts\install-local-path.ps1'

# --------------------------------------------------
# 2. Namespaces and service account
# --------------------------------------------------

Write-Host '[2/9] Applying namespaces and service account...' -ForegroundColor Cyan

Invoke-KubectlChecked apply -f .\security\namespaces.yaml
Invoke-KubectlChecked apply -f .\security\rbac\platform-api.yaml

# --------------------------------------------------
# 3. Create or reuse credentials
# --------------------------------------------------

Write-Host '[3/9] Creating/reusing application credentials...' -ForegroundColor Cyan

$credentialDir = Join-Path $env:USERPROFILE '.enterprise-platform'
$credentialFile = Join-Path $credentialDir 'platform-credentials.json'

New-Item -ItemType Directory -Path $credentialDir -Force | Out-Null

$stored = if (Test-Path $credentialFile) {
    Get-Content $credentialFile -Raw | ConvertFrom-Json
}
else {
    [pscustomobject]@{}
}

$dbPassword = Get-ExistingSecretValue `
    -Namespace 'platform' `
    -Name 'platform-secrets' `
    -Key 'POSTGRES_PASSWORD'

if (-not $dbPassword) {
    $dbPassword = $stored.postgres_password
}

if (-not $dbPassword) {
    $existingPostgresPvc = (
        & kubectl get pvc postgres-data-postgres-0 `
            -n platform `
            --ignore-not-found `
            -o name 2>$null | Out-String
    ).Trim()

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not inspect PostgreSQL PVC.'
    }

    if ($existingPostgresPvc) {
        throw 'A PostgreSQL PVC already exists but its original password is unavailable. Restore platform-secrets/POSTGRES_PASSWORD before continuing.'
    }

    $dbPassword = New-RandomSecret
}

$redisPassword = Get-ExistingSecretValue `
    -Namespace 'platform' `
    -Name 'platform-secrets' `
    -Key 'REDIS_PASSWORD'

if (-not $redisPassword) {
    $redisPassword = $stored.redis_password
}

if (-not $redisPassword) {
    $redisPassword = New-RandomSecret
}

$jwtSecret = Get-ExistingSecretValue `
    -Namespace 'platform' `
    -Name 'platform-secrets' `
    -Key 'JWT_SECRET'

if (-not $jwtSecret) {
    $jwtSecret = $stored.jwt_secret
}

if (-not $jwtSecret) {
    $jwtSecret = New-RandomSecret
}

$bootstrapAdminPassword = Get-ExistingSecretValue `
    -Namespace 'platform' `
    -Name 'platform-secrets' `
    -Key 'BOOTSTRAP_ADMIN_PASSWORD'

if (-not $bootstrapAdminPassword) {
    $bootstrapAdminPassword = $stored.bootstrap_admin_password
}

if (-not $bootstrapAdminPassword) {
    $bootstrapAdminPassword = New-RandomSecret -Bytes 32
}

$credentials = [ordered]@{
    postgres_db              = 'platform'
    postgres_user            = 'platform'
    postgres_password        = $dbPassword
    redis_password           = $redisPassword
    jwt_secret               = $jwtSecret
    bootstrap_admin_password = $bootstrapAdminPassword
}

$credentials | ConvertTo-Json |
    Set-Content -Path $credentialFile -Encoding UTF8

# Apply the complete PostgreSQL/application Secret once.

Apply-Secret -Name 'platform-secrets' -Namespace 'platform' -Values @{
    POSTGRES_DB              = 'platform'
    POSTGRES_USER            = 'platform'
    POSTGRES_PASSWORD        = $dbPassword
    REDIS_PASSWORD           = $redisPassword
    JWT_SECRET               = $jwtSecret
    BOOTSTRAP_ADMIN_PASSWORD = $bootstrapAdminPassword
}

# Verify required database credentials exist.

$secretJson = & kubectl get secret platform-secrets `
    -n platform -o json

if ($LASTEXITCODE -ne 0) {
    throw 'Could not verify platform-secrets.'
}

$secretObject = $secretJson | ConvertFrom-Json

$requiredKeys = @(
    'POSTGRES_DB',
    'POSTGRES_USER',
    'POSTGRES_PASSWORD',
    'REDIS_PASSWORD',
    'JWT_SECRET',
    'BOOTSTRAP_ADMIN_PASSWORD'
)

foreach ($key in $requiredKeys) {
    if (-not $secretObject.data.$key) {
        throw "Missing required PostgreSQL Secret key: $key"
    }
}

# Create the temporary API staging Secret.
# OpenBao will copy these values into secret/platform/runtime.

$dbPasswordEncoded = [Uri]::EscapeDataString($dbPassword)

$databaseUrl = "postgresql://platform:$dbPasswordEncoded@postgres.platform.svc.cluster.local:5432/platform"
$redisPasswordEncoded = [Uri]::EscapeDataString($redisPassword)
$redisUrl = "redis://:$redisPasswordEncoded@redis.platform.svc.cluster.local:6379/0"

Apply-Secret -Name 'platform-api-secrets' -Namespace 'platform' -Values @{
    DATABASE_URL             = $databaseUrl
    REDIS_URL                = $redisUrl
    JWT_SECRET               = $jwtSecret
    BOOTSTRAP_ADMIN_USERNAME = 'platform-admin'
    BOOTSTRAP_ADMIN_EMAIL    = 'admin@enterprise-platform.local'
    BOOTSTRAP_ADMIN_PASSWORD = $bootstrapAdminPassword
}

Write-Host 'Application and API staging credentials verified.' -ForegroundColor Green

# --------------------------------------------------
# 4. PostgreSQL and Redis
# --------------------------------------------------

Write-Host '[4/9] Deploying PostgreSQL and Redis...' -ForegroundColor Cyan

Invoke-KubectlChecked apply -f .\platform\postgresql\
Invoke-KubectlChecked apply -f .\platform\redis\

Write-Host 'Waiting for PostgreSQL...' -ForegroundColor Yellow

Invoke-KubectlChecked rollout status statefulset/postgres `
    -n platform --timeout=180s

Write-Host 'Waiting for Redis...' -ForegroundColor Yellow

Invoke-KubectlChecked rollout status deployment/redis `
    -n platform --timeout=120s

# --------------------------------------------------
# 5. OpenBao
# --------------------------------------------------

Write-Host '[5/9] Provisioning OpenBao...' -ForegroundColor Cyan

# Capture the existing AppRole credentials and API deployment state. The API
# reads its bootstrap files only at startup, so a rotated SecretID requires a
# rollout restart; an unchanged SecretID does not.
$previousRoleId = Get-ExistingSecretValue -Namespace 'platform' -Name 'platform-api-openbao-auth' -Key 'OPENBAO_ROLE_ID'
$previousSecretId = Get-ExistingSecretValue -Namespace 'platform' -Name 'platform-api-openbao-auth' -Key 'OPENBAO_SECRET_ID'
$apiDeploymentBeforeProvision = (
    & kubectl get deployment platform-api -n platform --ignore-not-found -o name 2>$null |
        Out-String
).Trim()

if ($LASTEXITCODE -ne 0) {
    throw 'Could not inspect the existing platform-api Deployment.'
}

Invoke-ScriptChecked '.\scripts\provision-openbao.ps1'

$currentRoleId = Get-ExistingSecretValue -Namespace 'platform' -Name 'platform-api-openbao-auth' -Key 'OPENBAO_ROLE_ID'
$currentSecretId = Get-ExistingSecretValue -Namespace 'platform' -Name 'platform-api-openbao-auth' -Key 'OPENBAO_SECRET_ID'
$appRoleCredentialsChanged = (
    $previousRoleId -ne $currentRoleId -or
    $previousSecretId -ne $currentSecretId
)

# --------------------------------------------------
# 6. NetworkPolicies
# --------------------------------------------------

Write-Host '[6/9] Applying NetworkPolicies...' -ForegroundColor Cyan

Invoke-KubectlChecked apply -f .\security\networkpolicies.yaml

# --------------------------------------------------
# 7. Platform API
# --------------------------------------------------

Write-Host '[7/9] Building and deploying platform API...' -ForegroundColor Cyan

if (-not $SkipBuild) {

    & docker build `
        -t platform-api:local `
        -f .\platform\api\Dockerfile `
        .\platform\api

    if ($LASTEXITCODE -ne 0) {
        throw 'API image build failed.'
    }

    & kind load docker-image platform-api:local --name $ClusterName

    if ($LASTEXITCODE -ne 0) {
        throw 'Loading API image into kind failed.'
    }
}

Invoke-KubectlChecked apply -f .\platform\api\api-deployment.yaml

if ($apiDeploymentBeforeProvision -and $appRoleCredentialsChanged) {
    Write-Host 'OpenBao AppRole credentials changed; restarting the API to reload mounted files...' -ForegroundColor Yellow
    Invoke-KubectlChecked rollout restart deployment/platform-api -n platform
}

Invoke-KubectlChecked rollout status deployment/platform-api `
    -n platform --timeout=180s

# --------------------------------------------------
# 8. Gateway TLS
# --------------------------------------------------

Write-Host '[8/9] Enabling gateway TLS...' -ForegroundColor Cyan

Invoke-ScriptChecked '.\scripts\enable-gateway-tls.ps1'

Invoke-KubectlChecked apply -f .\platform\gateway\

Invoke-KubectlChecked rollout status deployment/platform-gateway `
    -n platform --timeout=120s

# --------------------------------------------------
# 9. Smoke tests
# --------------------------------------------------

Write-Host '[9/9] Running smoke tests...' -ForegroundColor Cyan

Invoke-ScriptChecked '.\scripts\test-openbao.ps1'

if (-not $SkipNetworkTests) {
    Invoke-ScriptChecked '.\scripts\verify-network-policies.ps1'
}

Write-Host ''
Write-Host 'Security baseline deployment finished.' -ForegroundColor Green
Write-Host "Credentials file : $credentialFile"
Write-Host "OpenBao init file: $(Join-Path $credentialDir 'openbao-init.json')"
Write-Host 'Run .\scripts\verify-security.ps1 for a full check.'
