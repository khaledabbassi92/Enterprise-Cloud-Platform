
[CmdletBinding()]
param(
    [switch]$RotateTlsCertificate
)

$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

# Recovery material now lives in the project root.
$keyFile = Join-Path $root 'openbao-init.json'

$namespace = 'secrets'
$pod = 'openbao-0'
$container = 'openbao'

$baoEnv = @(
    'env'
    'BAO_ADDR=https://127.0.0.1:8200'
    'BAO_CACERT=/openbao/tls/tls.crt'
)

function Invoke-Bao {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$BaoArgs,

        [string]$Token,

        [switch]$AllowNonZero
    )

    $command = @(
        'exec', '-n', $namespace, $pod,
        '-c', $container, '--'
    ) + $baoEnv

    if ($Token) {
        $command += "BAO_TOKEN=$Token"
    }

    $command += 'bao'
    $command += $BaoArgs

    # Retry transient Kubernetes container-startup failures.
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $stderrFile = Join-Path $env:TEMP (
            'openbao-stderr-' + [guid]::NewGuid().ToString('N') + '.txt'
        )

        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'

        try {
            $stdout = & kubectl @command 2> $stderrFile
            $exitCode = $LASTEXITCODE

            $stderr = ''
            if (Test-Path $stderrFile) {
                $stderr = Get-Content $stderrFile -Raw
            }

            $output = ($stdout | Out-String).Trim()

            if ($exitCode -eq 0 -or $AllowNonZero) {
                return $output
            }

            $combined = "$output`n$stderr"

            if (
                $combined -match 'container not found|unable to upgrade connection|container is not running|pod not found|is terminating'
            ) {
                if ($attempt -lt 10) {
                    Start-Sleep -Seconds 3
                    continue
                }
            }

            throw "OpenBao command failed ($exitCode).`n$combined"
        }
        finally {
            $ErrorActionPreference = $previousPreference
            Remove-Item $stderrFile -Force -ErrorAction SilentlyContinue
        }
    }

    throw 'Could not execute commands inside the OpenBao container.'
}

function New-OpenBaoCertificate {
    $openssl = Get-Command openssl -ErrorAction SilentlyContinue

    if (-not $openssl) {
        throw 'OpenSSL is required. Git for Windows normally includes openssl.exe.'
    }

    $temp = Join-Path $env:TEMP (
        'openbao-tls-' + [guid]::NewGuid().ToString('N')
    )

    New-Item -ItemType Directory -Path $temp -Force | Out-Null

    $conf = Join-Path $temp 'openssl.cnf'
    $key = Join-Path $temp 'tls.key'
    $cert = Join-Path $temp 'tls.crt'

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
'@ | Set-Content -Path $conf -Encoding ascii

    try {
        & $openssl.Source req -x509 -nodes -days 825 `
            -newkey rsa:3072 -keyout $key -out $cert -config $conf

        if ($LASTEXITCODE -ne 0) {
            throw 'OpenSSL certificate generation failed.'
        }

        & kubectl create secret generic openbao-tls -n secrets `
            --from-file=tls.crt=$cert `
            --from-file=tls.key=$key

        if ($LASTEXITCODE -ne 0) {
            throw 'Could not create the openbao-tls Secret.'
        }
    }
    finally {
        Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------
# 1. Namespaces
# ---------------------------------------------------------

Write-Host '[1/6] Applying namespaces...' -ForegroundColor Cyan

& kubectl apply -f .\security\namespaces.yaml

if ($LASTEXITCODE -ne 0) {
    throw 'Could not apply namespaces.'
}

# ---------------------------------------------------------
# 2. TLS
# ---------------------------------------------------------

Write-Host '[2/6] Preparing OpenBao TLS...' -ForegroundColor Cyan

$existingTls = (
    & kubectl get secret openbao-tls -n secrets `
        --ignore-not-found -o name 2>$null | Out-String
).Trim()

if ($RotateTlsCertificate -and $existingTls) {
    & kubectl delete secret openbao-tls -n secrets

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not delete the old OpenBao TLS Secret.'
    }

    $existingTls = ''
}

if (-not $existingTls) {
    New-OpenBaoCertificate
    Write-Host 'Created OpenBao TLS certificate.'
}
else {
    Write-Host 'Reusing existing openbao-tls Secret.'
}

# Publish the public certificate to the platform namespace.

$caB64 = (
    & kubectl get secret openbao-tls -n secrets `
        -o 'jsonpath={.data.tls\.crt}' 2>$null | Out-String
).Trim()

if (-not $caB64) {
    throw 'openbao-tls has no tls.crt.'
}

$caFile = Join-Path $env:TEMP (
    'openbao-ca-' + [guid]::NewGuid().ToString('N') + '.crt'
)

try {
    [IO.File]::WriteAllBytes(
        $caFile,
        [Convert]::FromBase64String($caB64)
    )

    $caManifest = & kubectl create secret generic openbao-ca `
        -n platform --from-file=ca.crt=$caFile `
        --dry-run=client -o yaml

    if ($LASTEXITCODE -ne 0 -or -not $caManifest) {
        throw 'Could not render the openbao-ca Secret.'
    }

    $caManifest | & kubectl apply -f - | Out-Host

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not apply the openbao-ca Secret.'
    }
}
finally {
    Remove-Item $caFile -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------
# 3. OpenBao deployment
# ---------------------------------------------------------

Write-Host '[3/6] Applying OpenBao StatefulSet and Service...' -ForegroundColor Cyan

& kubectl apply -f .\security\openbao\openbao.yaml

if ($LASTEXITCODE -ne 0) {
    throw 'OpenBao manifest apply failed.'
}

# Do not force a restart on every provisioning run.
# Kubernetes automatically rolls out actual StatefulSet template changes.
# Certificate rotation is the exception because the mounted certificate
# needs to be reloaded by the OpenBao process.

if ($RotateTlsCertificate) {
    & kubectl rollout restart statefulset/openbao -n secrets

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not restart OpenBao after TLS rotation.'
    }
}

Write-Host 'Waiting for OpenBao container...' -ForegroundColor DarkCyan

$running = $false

for ($i = 0; $i -lt 90; $i++) {
    $podText = (
        & kubectl get pod $pod -n $namespace -o json 2>$null |
            Out-String
    ).Trim()

    if ($podText) {
        $podInfo = $podText | ConvertFrom-Json

        $containerStatus = @(
            $podInfo.status.containerStatuses |
                Where-Object { $_.name -eq $container }
        ) | Select-Object -First 1

        if (
            $podInfo.status.phase -eq 'Running' -and
            $containerStatus -and
            $containerStatus.state.running
        ) {
            $running = $true
            break
        }
    }

    Start-Sleep -Seconds 2
}

if (-not $running) {
    & kubectl describe pod $pod -n $namespace
    throw 'OpenBao container did not reach Running state.'
}

Write-Host 'OpenBao container is running.' -ForegroundColor Green

# ---------------------------------------------------------
# 4. Initialization and recovery material
# ---------------------------------------------------------

Write-Host '[4/6] Checking initialization and recovery material...' -ForegroundColor Cyan

$statusText = Invoke-Bao -BaoArgs @(
    'status', '-format=json'
) -AllowNonZero

try {
    $status = $statusText | ConvertFrom-Json
}
catch {
    throw "OpenBao status was not valid JSON.`n$statusText"
}

if (-not $status.initialized) {
    Write-Host 'Initializing OpenBao with 5 shares and threshold 3...'

    $initText = Invoke-Bao -BaoArgs @(
        'operator', 'init',
        '-key-shares=5',
        '-key-threshold=3',
        '-format=json'
    )

    $init = $initText | ConvertFrom-Json

    $init | ConvertTo-Json -Depth 6 |
        Set-Content -Path $keyFile -Encoding utf8

    Write-Warning "Recovery material saved to $keyFile. Protect this file carefully."
}
else {
    if (-not (Test-Path $keyFile)) {
        throw @"
OpenBao is initialized, but recovery material is missing:
$keyFile

Restore the ORIGINAL recovery JSON. Do not delete the PVC or initialize OpenBao again.
"@
    }

    $init = Get-Content $keyFile -Raw | ConvertFrom-Json
}

$keys = @($init.unseal_keys_b64)

if ($keys.Count -lt 3) {
    throw 'The recovery JSON must contain at least 3 unseal keys.'
}

if (($keys | Select-Object -Unique).Count -lt 3) {
    throw 'The recovery keys must be distinct.'
}

if (-not $init.root_token) {
    throw 'The recovery JSON is missing root_token.'
}

$rootToken = [string]$init.root_token

# ---------------------------------------------------------
# 5. Automatic unseal
# ---------------------------------------------------------

Write-Host '[5/6] Automatically unsealing OpenBao...' -ForegroundColor Cyan

$statusText = Invoke-Bao -BaoArgs @(
    'status', '-format=json'
) -AllowNonZero

$status = $statusText | ConvertFrom-Json

if ($status.sealed) {
    $threshold = [int]$status.t
    $progress = [int]$status.progress

    if ($keys.Count -lt $threshold) {
        throw "OpenBao requires $threshold recovery shares."
    }

    for ($i = $progress; $i -lt $threshold; $i++) {
        Write-Host "Submitting recovery share $($i + 1)/$threshold..."

        $null = Invoke-Bao -BaoArgs @(
            'operator', 'unseal', [string]$keys[$i]
        )
    }
}

$statusText = Invoke-Bao -BaoArgs @(
    'status', '-format=json'
) -AllowNonZero

$status = $statusText | ConvertFrom-Json

if ($status.sealed -or -not $status.initialized) {
    throw 'OpenBao did not reach initialized and unsealed state.'
}

& kubectl wait --for=condition=Ready "pod/$pod" `
    -n $namespace --timeout=120s

if ($LASTEXITCODE -ne 0) {
    throw 'OpenBao did not become Ready after unsealing.'
}

Write-Host 'OpenBao successfully unsealed.' -ForegroundColor Green

# ---------------------------------------------------------
# 6. KV, policy, AppRole and API integration
# ---------------------------------------------------------

Write-Host '[6/6] Configuring KV, policy and API authentication...' -ForegroundColor Cyan

# Enable KV v2 if necessary.

$mountsText = Invoke-Bao -BaoArgs @(
    'secrets', 'list', '-format=json'
) -Token $rootToken

$mounts = $mountsText | ConvertFrom-Json

if (-not $mounts.PSObject.Properties['secret/']) {
    $null = Invoke-Bao -BaoArgs @(
        'secrets', 'enable', '-path=secret', '-version=2', 'kv'
    ) -Token $rootToken
}

# Install least-privilege API policy.

$policy = (
    Get-Content .\security\policies\platform-api.hcl -Raw
).TrimStart([char]0xFEFF)

$policyCommand = @(
    'exec', '-i', '-n', $namespace, $pod,
    '-c', $container, '--',
    'env',
    'BAO_ADDR=https://127.0.0.1:8200',
    'BAO_CACERT=/openbao/tls/tls.crt',
    "BAO_TOKEN=$rootToken",
    'bao', 'policy', 'write', 'platform-api', '-'
)

$previousPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'

try {
    $policy | & kubectl @policyCommand | Out-Null

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not write platform-api policy.'
    }
}
finally {
    $ErrorActionPreference = $previousPreference
}

# Seed runtime credentials from the temporary staging Secret.

Write-Host 'Checking API runtime secrets...'

$stagingText = (
    & kubectl get secret platform-api-secrets -n platform `
        -o json 2>$null | Out-String
).Trim()

$runtimeKeys = @(
    'DATABASE_URL'
    'REDIS_URL'
    'JWT_SECRET'
    'BOOTSTRAP_ADMIN_USERNAME'
    'BOOTSTRAP_ADMIN_EMAIL'
    'BOOTSTRAP_ADMIN_PASSWORD'
)

if ($stagingText) {
    $staging = $stagingText | ConvertFrom-Json

    $kvArgs = @('kv', 'put', 'secret/platform/runtime')

    foreach ($name in $runtimeKeys) {
        $encoded = $staging.data.$name

        if (-not $encoded) {
            throw "Staging Secret is missing $name."
        }

        $value = [Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String($encoded)
        )

        $kvArgs += "$name=$value"
    }

    $null = Invoke-Bao -BaoArgs $kvArgs -Token $rootToken
}
else {
    # Existing OpenBao runtime secret must be present on reruns.
    $null = Invoke-Bao -BaoArgs @(
        'kv', 'get', '-format=json', 'secret/platform/runtime'
    ) -Token $rootToken
}

# Configure AppRole.

Write-Host 'Configuring API AppRole...'

$authText = Invoke-Bao -BaoArgs @(
    'auth', 'list', '-format=json'
) -Token $rootToken

$authMethods = $authText | ConvertFrom-Json

if (-not $authMethods.PSObject.Properties['approle/']) {
    $null = Invoke-Bao -BaoArgs @(
        'auth', 'enable', 'approle'
    ) -Token $rootToken
}

$null = Invoke-Bao -BaoArgs @(
    'write',
    'auth/approle/role/platform-api',
    'token_policies=platform-api',
    'token_ttl=1h',
    'token_max_ttl=4h',
    'secret_id_ttl=0',
    'secret_id_num_uses=0'
) -Token $rootToken

$roleText = Invoke-Bao -BaoArgs @(
    'read', '-format=json',
    'auth/approle/role/platform-api/role-id'
) -Token $rootToken

$roleId = [string](($roleText | ConvertFrom-Json).data.role_id)

# Preserve old SecretID for safe rotation.

$previousSecretId = $null
$previousRoleId = $null

$previousAuthText = (
    & kubectl get secret platform-api-openbao-auth `
        -n platform `
        --ignore-not-found `
        -o json | Out-String
).Trim()

if ($LASTEXITCODE -ne 0) {
    throw "Failed to inspect existing AppRole Kubernetes Secret."
}

if ($LASTEXITCODE -ne 0) {
    throw "Failed to check existing platform-api-openbao-auth Secret."
}

if ($previousAuthText) {
    $previousAuth = $previousAuthText | ConvertFrom-Json

    if ($previousAuth.data.OPENBAO_ROLE_ID) {
        $previousRoleId = [Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String(
                $previousAuth.data.OPENBAO_ROLE_ID
            )
        )
    }

    if ($previousAuth.data.OPENBAO_SECRET_ID) {
        $previousSecretId = [Text.Encoding]::UTF8.GetString(
            [Convert]::FromBase64String(
                $previousAuth.data.OPENBAO_SECRET_ID
            )
        )
    }
}

$secretIdText = Invoke-Bao -BaoArgs @(
    'write', '-f', '-format=json',
    'auth/approle/role/platform-api/secret-id'
) -Token $rootToken

$secretId = [string](($secretIdText | ConvertFrom-Json).data.secret_id)

if (-not $roleId -or -not $secretId) {
    throw 'OpenBao did not return AppRole credentials.'
}

# Store credentials in Kubernetes using the exact environment names
# expected by the Python application.

$authManifest = & kubectl create secret generic `
    platform-api-openbao-auth -n platform `
    "--from-literal=OPENBAO_ROLE_ID=$roleId" `
    "--from-literal=OPENBAO_SECRET_ID=$secretId" `
    --dry-run=client -o yaml

if ($LASTEXITCODE -ne 0 -or -not $authManifest) {
    throw 'Could not create AppRole Secret manifest.'
}

$authManifest | & kubectl apply -f -

if ($LASTEXITCODE -ne 0) {
    throw 'Could not apply AppRole Kubernetes Secret.'
}

& kubectl get secret platform-api-openbao-auth -n platform | Out-Null

if ($LASTEXITCODE -ne 0) {
    throw 'AppRole Secret was not found after applying it.'
}

$authManifest | & kubectl apply -f - | Out-Null

if ($LASTEXITCODE -ne 0) {
    throw 'Could not apply AppRole Kubernetes Secret.'
}

# Revoke previous SecretID only after replacement is stored.

if ($previousSecretId -and $previousRoleId -eq $roleId) {
    try {
        $lookupText = Invoke-Bao -BaoArgs @(
            'write', '-format=json',
            'auth/approle/role/platform-api/secret-id/lookup',
            "secret_id=$previousSecretId"
        ) -Token $rootToken

        $oldAccessor = [string](
            ($lookupText | ConvertFrom-Json).data.secret_id_accessor
        )

        if ($oldAccessor) {
            $null = Invoke-Bao -BaoArgs @(
                'write',
                'auth/approle/role/platform-api/secret-id/destroy',
                "secret_id_accessor=$oldAccessor"
            ) -Token $rootToken
        }
    }
    catch {
        Write-Warning 'Previous AppRole SecretID could not be revoked automatically.'
    }
}

# Configure the API deployment:
# - Remove the temporary staging Secret envFrom.
# - Inject AppRole credentials using secretKeyRef.
# - Mount the OpenBao CA certificate.
# - Set OPENBAO_CACERT.
# - Preserve the existing OPENBAO_ADDR.

$apiDeploymentText = (
    & kubectl get deployment platform-api -n platform `
        -o json 2>$null | Out-String
).Trim()

if ($apiDeploymentText) {
    $patch = @{
        spec = @{
            template = @{
                spec = @{
                    containers = @(
                        @{
                            name = 'api'
                            envFrom = @()
                            env = @(
                                @{
                                    name = 'OPENBAO_ADDR'
                                    value = 'https://openbao.secrets.svc.cluster.local:8200'
                                }
                                @{
                                    name = 'OPENBAO_CACERT'
                                    value = '/var/run/openbao/ca.crt'
                                }
                                @{
                                    name = 'OPENBAO_ROLE_ID'
                                    valueFrom = @{
                                        secretKeyRef = @{
                                            name = 'platform-api-openbao-auth'
                                            key = 'OPENBAO_ROLE_ID'
                                        }
                                    }
                                }
                                @{
                                    name = 'OPENBAO_SECRET_ID'
                                    valueFrom = @{
                                        secretKeyRef = @{
                                            name = 'platform-api-openbao-auth'
                                            key = 'OPENBAO_SECRET_ID'
                                        }
                                    }
                                }
                            )
                            volumeMounts = @(
                                @{
                                    name = 'openbao-ca'
                                    mountPath = '/var/run/openbao'
                                    readOnly = $true
                                }
                            )
                        }
                    )
                    volumes = @(
                        @{
                            name = 'openbao-ca'
                            secret = @{
                                secretName = 'openbao-ca'
                                items = @(
                                    @{
                                        key = 'ca.crt'
                                        path = 'ca.crt'
                                    }
                                )
                            }
                        }
                    )
                }
            }
        }
    }

    $patchJson = $patch | ConvertTo-Json -Depth 15 -Compress

    & kubectl patch deployment platform-api -n platform `
        --type=strategic -p $patchJson

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not configure the platform API deployment.'
    }

    Write-Host 'Waiting for API rollout...'

    & kubectl rollout status deployment/platform-api `
        -n platform --timeout=180s

    if ($LASTEXITCODE -ne 0) {
        throw 'API rollout failed. Inspect platform-api logs.'
    }
}
else {
    Write-Warning 'platform-api deployment not found. AppRole credentials were provisioned but deployment integration was skipped.'
}

# Remove temporary staging credentials after successful configuration.

if ($stagingText) {
    & kubectl delete secret platform-api-secrets `
        -n platform --ignore-not-found

    if ($LASTEXITCODE -ne 0) {
        throw 'Could not remove temporary runtime-secret staging Secret.'
    }
}

Write-Host "`nOpenBao provisioning completed." -ForegroundColor Green
Write-Host 'TLS, unseal, KV v2, policy and AppRole configured.'
Write-Host 'API environment and CA certificate integration configured.'

Write-Host "`n========== SECRETS NAMESPACE ==========" -ForegroundColor Cyan
& kubectl get pods,services,pvc -n secrets

Write-Host "`n========== PLATFORM NAMESPACE ==========" -ForegroundColor Cyan
& kubectl get deployments,pods -n platform
