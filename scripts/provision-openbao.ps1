
[CmdletBinding()]
param(
    [switch]$RotateTlsCertificate
)

$ErrorActionPreference = 'Stop'

$Root = Split-Path $PSScriptRoot -Parent
Set-Location $Root

$Namespace = 'secrets'
$Pod = 'openbao-0'
$Container = 'openbao'

$CredentialDirectory = Join-Path $env:USERPROFILE '.enterprise-platform'
$RecoveryFile = Join-Path $CredentialDirectory 'openbao-init.json'

New-Item -ItemType Directory -Path $CredentialDirectory -Force |
    Out-Null

function Invoke-Kubectl {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    & kubectl @Arguments

    if ($LASTEXITCODE -ne 0) {
        throw "kubectl failed: $($Arguments -join ' ')"
    }
}

function Invoke-Bao {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$BaoArgs,

        [string]$Token,

        [switch]$AllowNonZero
    )

    $Arguments = @(
        'exec',
        '-n', $Namespace,
        $Pod,
        '-c', $Container,
        '--',
        'env',
        'BAO_ADDR=https://127.0.0.1:8200',
        'BAO_CACERT=/openbao/tls/tls.crt'
    )

    if ($Token) {
        $Arguments += "BAO_TOKEN=$Token"
    }

    $Arguments += 'bao'
    $Arguments += $BaoArgs

    $PreviousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    try {
        if ($AllowNonZero) {
			$Output = & kubectl @Arguments 2>$null
		}
		else {
			$Output = & kubectl @Arguments 2>&1
		}
        $ExitCode = $LASTEXITCODE
        $Text = ($Output | Out-String).Trim()

        if ($ExitCode -ne 0 -and -not $AllowNonZero) {
            throw "OpenBao command failed ($ExitCode):`n$Text"
        }

        return $Text
    }
    finally {
        $ErrorActionPreference = $PreviousPreference
    }
}

function New-OpenBaoCertificate {
    $OpenSSL = Get-Command openssl -ErrorAction SilentlyContinue

    if (-not $OpenSSL) {
        throw 'OpenSSL is required to generate the OpenBao TLS certificate.'
    }

    $TempDirectory = Join-Path $env:TEMP (
        'openbao-tls-' + [guid]::NewGuid().ToString('N')
    )

    New-Item -ItemType Directory -Path $TempDirectory -Force |
        Out-Null

    $ConfigFile = Join-Path $TempDirectory 'openssl.cnf'
    $KeyFile = Join-Path $TempDirectory 'tls.key'
    $CertificateFile = Join-Path $TempDirectory 'tls.crt'

    @'
[req]
distinguished_name = dn
x509_extensions = v3_ca
prompt = no

[dn]
CN = openbao

[v3_ca]
subjectAltName = @alt_names
basicConstraints = critical,CA:TRUE
keyUsage = critical,digitalSignature,keyEncipherment,keyCertSign
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always

[alt_names]
DNS.1 = localhost
DNS.2 = openbao
DNS.3 = openbao.secrets
DNS.4 = openbao.secrets.svc
DNS.5 = openbao.secrets.svc.cluster.local
IP.1 = 127.0.0.1
'@ | Set-Content -Path $ConfigFile -Encoding ascii

    try {
        & $OpenSSL.Source req -x509 -nodes -days 825 `
            -newkey rsa:3072 `
            -keyout $KeyFile `
            -out $CertificateFile `
            -config $ConfigFile

        if ($LASTEXITCODE -ne 0) {
            throw 'OpenSSL certificate generation failed.'
        }

        & kubectl create secret generic openbao-tls `
            -n secrets `
            "--from-file=tls.crt=$CertificateFile" `
            "--from-file=tls.key=$KeyFile"

        if ($LASTEXITCODE -ne 0) {
            throw 'Could not create openbao-tls Secret.'
        }
    }
    finally {
        Remove-Item $TempDirectory -Recurse -Force `
            -ErrorAction SilentlyContinue
    }
}

function Get-OpenBaoStatus {
    $StatusText = Invoke-Bao -BaoArgs @(
        'status',
        '-format=json'
    ) -AllowNonZero

    try {
        $Status = $StatusText | ConvertFrom-Json -ErrorAction Stop

        if ($null -eq $Status.initialized -or $null -eq $Status.sealed) {
            throw 'OpenBao status JSON is missing required fields.'
        }

        return $Status
    }
    catch {
        throw "Could not parse OpenBao status:`n$StatusText`n$($_.Exception.Message)"
    }
}

# ------------------------------------------------------------
# 1. Apply namespaces
# ------------------------------------------------------------

Write-Host '[1/6] Applying namespaces...' -ForegroundColor Cyan

Invoke-Kubectl @(
    'apply',
    '-f',
    '.\security\namespaces.yaml'
)

# ------------------------------------------------------------
# 2. TLS certificate
# ------------------------------------------------------------

Write-Host '[2/6] Preparing OpenBao TLS...' -ForegroundColor Cyan

$ExistingTls = (
    & kubectl get secret openbao-tls `
        -n secrets `
        --ignore-not-found `
        -o name 2>$null | Out-String
).Trim()

if ($LASTEXITCODE -ne 0) {
    throw 'Could not inspect openbao-tls Secret.'
}

if ($RotateTlsCertificate -and $ExistingTls) {
    Invoke-Kubectl @(
        'delete',
        'secret',
        'openbao-tls',
        '-n',
        'secrets'
    )

    $ExistingTls = ''
}

if (-not $ExistingTls) {
    New-OpenBaoCertificate
}
else {
    Write-Host 'Reusing existing OpenBao TLS certificate.'
}

# Copy public CA certificate into platform namespace.

$CertificateBase64 = (
    & kubectl get secret openbao-tls `
        -n secrets `
        -o 'jsonpath={.data.tls\.crt}' 2>$null | Out-String
).Trim()

if ($LASTEXITCODE -ne 0 -or -not $CertificateBase64) {
    throw 'Could not retrieve OpenBao TLS certificate.'
}

$CaFile = Join-Path $env:TEMP (
    'openbao-ca-' + [guid]::NewGuid().ToString('N') + '.crt'
)

try {
    [IO.File]::WriteAllBytes(
        $CaFile,
        [Convert]::FromBase64String($CertificateBase64)
    )

    $CaManifest = & kubectl create secret generic openbao-ca `
        -n platform `
        "--from-file=ca.crt=$CaFile" `
        --dry-run=client `
        -o yaml

    if ($LASTEXITCODE -ne 0 -or -not $CaManifest) {
        throw 'Could not generate openbao-ca Secret manifest.'
    }

    $CaManifest | & kubectl apply -f - | Out-Host

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not apply openbao-ca Secret.'
    }
}
finally {
    Remove-Item $CaFile -Force -ErrorAction SilentlyContinue
}

# ------------------------------------------------------------
# 3. Deploy OpenBao
# ------------------------------------------------------------

Write-Host '[3/6] Applying OpenBao StatefulSet and Service...' `
    -ForegroundColor Cyan

Invoke-Kubectl @(
    'apply',
    '-f',
    '.\security\openbao\openbao.yaml'
)

if ($RotateTlsCertificate) {
    Invoke-Kubectl @(
        'rollout',
        'restart',
        'statefulset/openbao',
        '-n',
        'secrets'
    )
}

Write-Host 'Waiting for OpenBao container...' -ForegroundColor Yellow

$Running = $false

for ($Attempt = 0; $Attempt -lt 90; $Attempt++) {
    $PodJson = (
        & kubectl get pod $Pod `
            -n $Namespace `
            -o json 2>$null | Out-String
    ).Trim()

    if ($LASTEXITCODE -eq 0 -and $PodJson) {
        $PodObject = $PodJson | ConvertFrom-Json

        $ContainerStatus = @(
            $PodObject.status.containerStatuses |
                Where-Object { $_.name -eq $Container }
        ) | Select-Object -First 1

        if (
            $PodObject.status.phase -eq 'Running' -and
            $ContainerStatus -and
            $ContainerStatus.state.running
        ) {
            $Running = $true
            break
        }
    }

    Start-Sleep -Seconds 2
}

if (-not $Running) {
    & kubectl describe pod $Pod -n $Namespace
    throw 'OpenBao container did not reach Running state.'
}

Write-Host 'OpenBao container is running.' -ForegroundColor Green

# ------------------------------------------------------------
# 4. Initialization and recovery material
# ------------------------------------------------------------

Write-Host '[4/6] Checking initialization and recovery material...' `
    -ForegroundColor Cyan

$Status = Get-OpenBaoStatus

if (-not $Status.initialized) {
    Write-Host 'Initializing OpenBao...'

    $InitText = Invoke-Bao -BaoArgs @(
        'operator',
        'init',
        '-key-shares=5',
        '-key-threshold=3',
        '-format=json'
    )

    $Init = $InitText | ConvertFrom-Json

    $Init | ConvertTo-Json -Depth 8 |
        Set-Content -Path $RecoveryFile -Encoding utf8

    Write-Warning "Recovery material saved to $RecoveryFile. Protect this file."
}
else {
    if (-not (Test-Path $RecoveryFile)) {
        throw @"
OpenBao is already initialized, but recovery material is missing.

Expected file:
$RecoveryFile

Restore the original recovery JSON. Do not delete the PVC or reinitialize OpenBao.
"@
    }

    $Init = Get-Content $RecoveryFile -Raw | ConvertFrom-Json
}

$UnsealKeys = @($Init.unseal_keys_b64)

if ($UnsealKeys.Count -lt 3) {
    throw 'Recovery material must contain at least three unseal keys.'
}

if (-not $Init.root_token) {
    throw 'Recovery material does not contain root_token.'
}

$RootToken = [string]$Init.root_token

# ------------------------------------------------------------
# 5. Unseal OpenBao
# ------------------------------------------------------------

Write-Host '[5/6] Automatically unsealing OpenBao...' `
    -ForegroundColor Cyan

$Status = Get-OpenBaoStatus

if ($Status.sealed) {
    $Threshold = [int]$Status.t
    $Progress = [int]$Status.progress

    if ($UnsealKeys.Count -lt $Threshold) {
        throw "OpenBao requires $Threshold unseal keys."
    }

    for ($Index = $Progress; $Index -lt $Threshold; $Index++) {
        Write-Host "Submitting unseal key $($Index + 1)/$Threshold..."

        $null = Invoke-Bao -BaoArgs @(
            'operator',
            'unseal',
            [string]$UnsealKeys[$Index]
        )
    }
}

$Status = Get-OpenBaoStatus

if ($Status.sealed -or -not $Status.initialized) {
    throw 'OpenBao is not initialized and unsealed.'
}

Invoke-Kubectl @(
    'wait',
    '--for=condition=Ready',
    "pod/$Pod",
    '-n',
    $Namespace,
    '--timeout=120s'
)

Write-Host 'OpenBao successfully unsealed.' -ForegroundColor Green

# ------------------------------------------------------------
# 6. KV, policy, AppRole and Kubernetes Secret
# ------------------------------------------------------------

Write-Host '[6/6] Configuring KV, policy and API authentication...' `
    -ForegroundColor Cyan

# Enable KV v2 if it is not already enabled.

$MountsText = Invoke-Bao -BaoArgs @(
    'secrets',
    'list',
    '-format=json'
) -Token $RootToken

$Mounts = $MountsText | ConvertFrom-Json

if (-not $Mounts.PSObject.Properties['secret/']) {
    $null = Invoke-Bao -BaoArgs @(
        'secrets',
        'enable',
        '-path=secret',
        '-version=2',
        'kv'
    ) -Token $RootToken
}

# Install the API policy.

$PolicyFile = '.\security\policies\platform-api.hcl'

if (-not (Test-Path $PolicyFile)) {
    throw "Policy file not found: $PolicyFile"
}

$PolicyText = Get-Content $PolicyFile -Raw

$PolicyCommand = @(
    'exec',
    '-i',
    '-n', $Namespace,
    $Pod,
    '-c', $Container,
    '--',
    'env',
    'BAO_ADDR=https://127.0.0.1:8200',
    'BAO_CACERT=/openbao/tls/tls.crt',
    "BAO_TOKEN=$RootToken",
    'bao',
    'policy',
    'write',
    'platform-api',
    '-'
)

$PreviousPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'

try {
    $PolicyText | & kubectl @PolicyCommand | Out-Null

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not install platform-api policy.'
    }
}
finally {
    $ErrorActionPreference = $PreviousPreference
}

# Seed KV runtime values from the temporary staging Secret.

Write-Host 'Checking API runtime secrets...'

$StagingText = (
    & kubectl get secret platform-api-secrets `
        -n platform `
        --ignore-not-found=true `
        -o json 2>$null | Out-String
).Trim()

if ($LASTEXITCODE -ne 0) {
    throw 'Could not inspect platform-api-secrets.'
}

$RuntimeKeys = @(
    'DATABASE_URL',
    'REDIS_URL',
    'JWT_SECRET',
    'BOOTSTRAP_ADMIN_USERNAME',
    'BOOTSTRAP_ADMIN_EMAIL',
    'BOOTSTRAP_ADMIN_PASSWORD'
)

if ($StagingText) {
    $Staging = $StagingText | ConvertFrom-Json

    $KvArguments = @(
        'kv',
        'put',
        'secret/platform/runtime'
    )

    foreach ($Key in $RuntimeKeys) {
        $EncodedValue = $Staging.data.$Key

        if (-not $EncodedValue) {
            throw "Staging Secret is missing required key: $Key"
        }

        $Value = [Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String($EncodedValue)
        )

        $KvArguments += "$Key=$Value"
    }

    $null = Invoke-Bao -BaoArgs $KvArguments -Token $RootToken
}
else {
    Write-Host 'Staging Secret absent; verifying existing OpenBao runtime data.'

    $RuntimeText = Invoke-Bao -BaoArgs @(
        'kv',
        'get',
        '-format=json',
        'secret/platform/runtime'
    ) -Token $RootToken

    $Runtime = ($RuntimeText | ConvertFrom-Json).data.data

    foreach ($Key in $RuntimeKeys) {
        if (-not $Runtime.PSObject.Properties[$Key]) {
            throw "Existing OpenBao runtime data is missing: $Key"
        }
    }
}

# Enable AppRole authentication if necessary.

$AuthText = Invoke-Bao -BaoArgs @(
    'auth',
    'list',
    '-format=json'
) -Token $RootToken

$AuthMethods = $AuthText | ConvertFrom-Json

if (-not $AuthMethods.PSObject.Properties['approle/']) {
    $null = Invoke-Bao -BaoArgs @(
        'auth',
        'enable',
        'approle'
    ) -Token $RootToken
}

# Configure AppRole.

$null = Invoke-Bao -BaoArgs @(
    'write',
    'auth/approle/role/platform-api',
    'token_policies=platform-api',
    'token_ttl=1h',
    'token_max_ttl=4h',
    'secret_id_ttl=0',
    'secret_id_num_uses=0'
) -Token $RootToken

# Retrieve Role ID.

$RoleText = Invoke-Bao -BaoArgs @(
    'read',
    '-format=json',
    'auth/approle/role/platform-api/role-id'
) -Token $RootToken

$RoleId = [string](($RoleText | ConvertFrom-Json).data.role_id)

if (-not $RoleId) {
    throw 'OpenBao did not return an AppRole Role ID.'
}

# Reuse the current Secret ID if the existing Kubernetes Secret
# already contains credentials for the same Role ID.

$ExistingAuthText = (
    & kubectl get secret platform-api-openbao-auth `
        -n platform `
        --ignore-not-found=true `
        -o json 2>$null | Out-String
).Trim()

if ($LASTEXITCODE -ne 0) {
    throw 'Could not inspect platform-api-openbao-auth.'
}

$ExistingRoleId = $null
$ExistingSecretId = $null

if ($ExistingAuthText) {
    $ExistingAuth = $ExistingAuthText | ConvertFrom-Json

    if ($ExistingAuth.data.OPENBAO_ROLE_ID) {
        $ExistingRoleId = [Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String(
                $ExistingAuth.data.OPENBAO_ROLE_ID
            )
        )
    }

    if ($ExistingAuth.data.OPENBAO_SECRET_ID) {
        $ExistingSecretId = [Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String(
                $ExistingAuth.data.OPENBAO_SECRET_ID
            )
        )
    }
}

if ($ExistingRoleId -eq $RoleId -and $ExistingSecretId) {
    $SecretId = $ExistingSecretId
    Write-Host 'Reusing existing AppRole Secret ID.'
}
else {
    $SecretIdText = Invoke-Bao -BaoArgs @(
        'write',
        '-f',
        '-format=json',
        'auth/approle/role/platform-api/secret-id'
    ) -Token $RootToken

    $SecretId = [string](
        ($SecretIdText | ConvertFrom-Json).data.secret_id
    )
}

if (-not $SecretId) {
    throw 'OpenBao did not return an AppRole Secret ID.'
}

# Create/update Kubernetes AppRole Secret without putting credentials in
# kubectl command-line arguments.

$RoleIdEncoded = [Convert]::ToBase64String(
    [Text.Encoding]::UTF8.GetBytes($RoleId)
)
$SecretIdEncoded = [Convert]::ToBase64String(
    [Text.Encoding]::UTF8.GetBytes($SecretId)
)

$AuthManifest = @(
    'apiVersion: v1',
    'kind: Secret',
    'metadata:',
    '  name: platform-api-openbao-auth',
    '  namespace: platform',
    'type: Opaque',
    'data:',
    "  OPENBAO_ROLE_ID: $RoleIdEncoded",
    "  OPENBAO_SECRET_ID: $SecretIdEncoded"
) -join "`n"

$AuthManifest | & kubectl apply -f - | Out-Host

if ($LASTEXITCODE -ne 0) {
    throw 'Could not apply platform-api-openbao-auth.'
}

# Remove temporary staging Secret only after successful KV seeding.

if ($StagingText) {
    Invoke-Kubectl @(
        'delete',
        'secret',
        'platform-api-secrets',
        '-n',
        'platform',
        '--ignore-not-found=true'
    )
}

# IMPORTANT:
# Do not patch or query the platform-api Deployment here.
# It is created later by apply-security-baseline.ps1.

Write-Host ''
Write-Host 'OpenBao provisioning completed successfully.' `
    -ForegroundColor Green

Write-Host 'OpenBao: initialized and unsealed'
Write-Host 'KV v2: secret/'
Write-Host 'Policy: platform-api'
Write-Host 'Authentication: AppRole'
Write-Host 'Kubernetes Secret: platform-api-openbao-auth'
Write-Host 'API Deployment: handled by apply-security-baseline.ps1'

Write-Host ''
Write-Host '=== SECRETS NAMESPACE ===' -ForegroundColor Cyan

& kubectl get pods,services,pvc -n secrets

Write-Host ''
Write-Host '=== PLATFORM NAMESPACE ===' -ForegroundColor Cyan

& kubectl get secrets -n platform
