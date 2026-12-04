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

    return [Convert]::ToBase64String($buffer).TrimEnd('=').Replace('+', '-').Replace('/', '_')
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

    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0) {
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

    $kubectlArgs = @(
        'create',
        'secret',
        'generic',
        $Name,
        '-n',
        $Namespace
    )

    foreach ($key in $Values.Keys) {
        $kubectlArgs += "--from-literal=$key=$($Values[$key])"
    }

    $kubectlArgs += @(
        '--dry-run=client',
        '-o',
        'yaml'
    )

    $manifest = (& kubectl @kubectlArgs | Out-String)

    if ($LASTEXITCODE -ne 0 -or -not $manifest) {
        throw "Could not render Secret $Namespace/$Name."
    }

    $manifest | & kubectl apply -f - | Out-Host

    if ($LASTEXITCODE -ne 0) {
        throw "Could not apply Secret $Namespace/$Name."
    }
}

# Verify Kubernetes context.
$context = (& kubectl config current-context 2>$null | Out-String).Trim()

if ($context -ne "kind-$ClusterName") {
    throw "Current kubectl context is '$context'. Select kind-$ClusterName before deploying."
}

# 1. Install CNI first, then persistent local storage.
Write-Host '[1/9] Installing Calico and persistent local storage...' -ForegroundColor Cyan

& kubectl get nodes

if ($LASTEXITCODE -ne 0) {
    throw 'Kubernetes cluster is not reachable.'
}

# Calico must be installed first because kindnet is disabled.
& .\scripts\install-calico.ps1 -ClusterName $ClusterName

if ($LASTEXITCODE -ne 0) {
    throw 'Calico installation failed.'
}

# Local-path provisioner requires Ready nodes.
& .\scripts\install-local-path.ps1

if ($LASTEXITCODE -ne 0) {
    throw 'Local storage installation failed.'
}

# 2. Apply namespaces and service account.
Write-Host '[2/9] Applying namespaces and service account...' -ForegroundColor Cyan

& kubectl apply -f .\security\namespaces.yaml

if ($LASTEXITCODE -ne 0) {
    throw 'Namespace apply failed.'
}

& kubectl apply -f .\security\rbac\platform-api.yaml

if ($LASTEXITCODE -ne 0) {
    throw 'Platform API service account apply failed.'
}

# 3. Create or reuse application credentials.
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

    if ($existingPostgresPvc) {
        throw 'A PostgreSQL PVC already exists but its original password is unavailable. Restore platform-secrets/POSTGRES_PASSWORD before continuing; refusing to rotate database credentials.'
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
    postgres_password        = $dbPassword
    redis_password           = $redisPassword
    jwt_secret               = $jwtSecret
    bootstrap_admin_password = $bootstrapAdminPassword
}

$credentials |
    ConvertTo-Json |
    Set-Content -Path $credentialFile -Encoding UTF8

Apply-Secret -Name 'platform-secrets' -Namespace 'platform' -Values @{
    POSTGRES_PASSWORD        = $dbPassword
    REDIS_PASSWORD           = $redisPassword
    JWT_SECRET               = $jwtSecret
    BOOTSTRAP_ADMIN_PASSWORD = $bootstrapAdminPassword
}

# 4. Deploy PostgreSQL and Redis.
Write-Host '[4/9] Deploying PostgreSQL and Redis...' -ForegroundColor Cyan

& kubectl apply -f .\platform\postgres\

if ($LASTEXITCODE -ne 0) {
    throw 'PostgreSQL manifest apply failed.'
}

& kubectl apply -f .\platform\redis\

if ($LASTEXITCODE -ne 0) {
    throw 'Redis manifest apply failed.'
}

& kubectl rollout status statefulset/postgres -n platform --timeout=180s

if ($LASTEXITCODE -ne 0) {
    throw 'PostgreSQL rollout failed.'
}

& kubectl rollout status deployment/redis -n platform --timeout=120s

if ($LASTEXITCODE -ne 0) {
    throw 'Redis rollout failed.'
}

# 5. Provision OpenBao.
Write-Host '[5/9] Provisioning OpenBao...' -ForegroundColor Cyan

& .\scripts\provision-openbao.ps1

if ($LASTEXITCODE -ne 0) {
    throw 'OpenBao provisioning failed.'
}

# 6. Apply NetworkPolicies.
Write-Host '[6/9] Applying NetworkPolicies...' -ForegroundColor Cyan

& kubectl apply -f .\security\networkpolicies.yaml

if ($LASTEXITCODE -ne 0) {
    throw 'NetworkPolicy apply failed.'
}

# 7. Build and deploy platform API.
Write-Host '[7/9] Building and deploying platform API...' -ForegroundColor Cyan

if (-not $SkipBuild) {
    docker build `
        -t platform-api:local `
        -f .\platform\api\Dockerfile `
        .\platform\api

    if ($LASTEXITCODE -ne 0) {
        throw 'API image build failed.'
    }

    kind load docker-image platform-api:local --name $ClusterName

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not load API image into Kind.'
    }
}

& kubectl apply -f .\platform\api\kubernetes\

if ($LASTEXITCODE -ne 0) {
    throw 'Platform API manifest apply failed.'
}

& kubectl rollout status deployment/platform-api -n platform --timeout=180s

if ($LASTEXITCODE -ne 0) {
    throw 'Platform API rollout failed.'
}

# 8. Enable gateway TLS.
Write-Host '[8/9] Enabling gateway TLS...' -ForegroundColor Cyan

& .\scripts\enable-gateway-tls.ps1

if ($LASTEXITCODE -ne 0) {
    throw 'Gateway TLS configuration failed.'
}

& kubectl apply -f .\platform\gateway\

if ($LASTEXITCODE -ne 0) {
    throw 'Gateway manifest apply failed.'
}

& kubectl rollout status deployment/platform-gateway -n platform --timeout=120s

if ($LASTEXITCODE -ne 0) {
    throw 'Platform gateway rollout failed.'
}

# 9. Run smoke tests.
Write-Host '[9/9] Running smoke tests...' -ForegroundColor Cyan

& .\scripts\test-openbao.ps1

if ($LASTEXITCODE -ne 0) {
    throw 'OpenBao smoke test failed.'
}

if (-not $SkipNetworkTests) {
    & .\scripts\verify-network-policies.ps1

    if ($LASTEXITCODE -ne 0) {
        throw 'NetworkPolicy verification failed.'
    }
}

Write-Host ''
Write-Host 'Security baseline deployment finished.' -ForegroundColor Green
Write-Host "Credentials file : $credentialFile"
Write-Host "OpenBao init file: $(Join-Path $credentialDir 'openbao-init.json')"
Write-Host 'Run .\scripts\verify-security.ps1 for a full check.'