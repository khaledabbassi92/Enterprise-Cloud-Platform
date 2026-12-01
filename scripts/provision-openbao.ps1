[CmdletBinding()]
param(
    [switch]$RotateTlsCertificate
)

# Local single-node OpenBao provisioning. Initialization material is stored
# outside the repository in %USERPROFILE%\.enterprise-platform.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

$keyDir  = Join-Path $env:USERPROFILE '.enterprise-platform'
$keyFile = Join-Path $keyDir 'openbao-init.json'
$baoEnv = @(
    'env',
    'BAO_ADDR=https://127.0.0.1:8200',
    'BAO_CACERT=/openbao/tls/tls.crt'
)


function Invoke-Bao {
    param(
        [Parameter(Mandatory = $true)][string[]]$BaoArgs,
        [string]$Token,
        [switch]$AllowNonZero
    )

    $command = @('exec', '-n', 'secrets', 'openbao-0', '--') + $baoEnv

    if ($Token) {
        $command += "BAO_TOKEN=$Token"
    }

    $command += 'bao'
    $command += $BaoArgs

    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    try {
        $stderrFile = Join-Path $env:TEMP (
            'openbao-stderr-' + [guid]::NewGuid().ToString('N') + '.txt'
        )

        try {
            $stdout = & kubectl @command 2> $stderrFile
            $exitCode = $LASTEXITCODE

            $stderr = ''
            if (Test-Path $stderrFile) {
                $stderr = Get-Content $stderrFile -Raw
            }

            $output = ($stdout | Out-String).Trim()

            if ($exitCode -ne 0 -and -not $AllowNonZero) {
                throw "OpenBao command failed ($exitCode).`n$output`n$stderr"
            }

            return $output
        }
        finally {
            Remove-Item $stderrFile -Force -ErrorAction SilentlyContinue
        }
    }
    finally {
        $ErrorActionPreference = $prevEAP
    }
}


function New-OpenBaoCertificate {
    $openssl = Get-Command openssl -ErrorAction SilentlyContinue
    if (-not $openssl) {
        throw 'OpenSSL is required. Git for Windows normally includes openssl.exe.'
    }

    $temp = Join-Path $env:TEMP ('openbao-tls-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp -Force | Out-Null
    $conf = Join-Path $temp 'openssl.cnf'
    $key  = Join-Path $temp 'tls.key'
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
        & $openssl.Source req -x509 -nodes -days 825 -newkey rsa:3072 `
            -keyout $key -out $cert -config $conf
        if ($LASTEXITCODE -ne 0) { throw 'OpenSSL certificate generation failed.' }

        & kubectl create secret generic openbao-tls -n secrets `
            --from-file=tls.crt=$cert --from-file=tls.key=$key
        if ($LASTEXITCODE -ne 0) { throw 'Could not create the openbao-tls Secret.' }
    }
    finally {
        Remove-Item -Path $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '[1/6] Applying namespaces...' -ForegroundColor Cyan
& kubectl apply -f .\security\namespaces.yaml
if ($LASTEXITCODE -ne 0) { throw 'Could not apply namespaces.' }

Write-Host '[2/6] Preparing OpenBao TLS...' -ForegroundColor Cyan
$existingTls = (& kubectl get secret openbao-tls -n secrets --ignore-not-found -o name 2>$null | Out-String).Trim()
if ($RotateTlsCertificate -and $existingTls) {
    & kubectl delete secret openbao-tls -n secrets
    if ($LASTEXITCODE -ne 0) { throw 'Could not delete the old OpenBao TLS Secret.' }
    $existingTls = ''
}
if (-not $existingTls) {
    New-OpenBaoCertificate
    Write-Host 'Created a self-signed CA/server certificate with service DNS SANs.'
} else {
    Write-Host 'Reusing existing openbao-tls Secret. Use -RotateTlsCertificate only if you intend to replace it.'
}

# The API runs in the platform namespace and cannot mount a Secret from secrets/.
# Publish only the public certificate (ca.crt) there for TLS verification.
$caB64 = (& kubectl get secret openbao-tls -n secrets -o 'jsonpath={.data.tls\.crt}' 2>$null | Out-String).Trim()
if (-not $caB64) { throw 'openbao-tls Secret has no tls.crt; cannot publish the CA.' }
$caFile = Join-Path $env:TEMP ('openbao-ca-' + [guid]::NewGuid().ToString('N') + '.crt')
try {
    [IO.File]::WriteAllBytes($caFile, [Convert]::FromBase64String($caB64))
    $caManifest = (& kubectl create secret generic openbao-ca -n platform `
        --from-file=ca.crt=$caFile --dry-run=client -o yaml | Out-String)
    if ($LASTEXITCODE -ne 0 -or -not $caManifest) { throw 'Could not render the openbao-ca Secret.' }
    $caManifest | & kubectl apply -f - | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Could not apply the openbao-ca Secret to the platform namespace.' }
}
finally {
    Remove-Item -Path $caFile -Force -ErrorAction SilentlyContinue
}

Write-Host '[3/6] Applying OpenBao StatefulSet and Service...' -ForegroundColor Cyan
$previousPodUid = (& kubectl get pod openbao-0 -n secrets -o jsonpath='{.metadata.uid}' 2>$null | Out-String).Trim()
& kubectl apply -f .\security\openbao\openbao.yaml
if ($LASTEXITCODE -ne 0) { throw 'OpenBao manifest apply failed.' }
# Ensure the running process has the current BAO_CACERT environment and TLS
# Secret mounted. The server will seal on restart and is unsealed below.
& kubectl rollout restart statefulset/openbao -n secrets
if ($LASTEXITCODE -ne 0) { throw 'Could not restart OpenBao to load the current TLS configuration.' }

Write-Host 'Waiting for the restarted openbao-0 pod to enter Running...' -ForegroundColor DarkCyan
$ready = $false
for ($i = 0; $i -lt 90; $i++) {
    $phase = (& kubectl get pod openbao-0 -n secrets -o jsonpath='{.status.phase}' 2>$null | Out-String).Trim()
    $containerReady = (& kubectl get pod openbao-0 -n secrets -o jsonpath='{.status.containerStatuses[0].ready}' 2>$null | Out-String).Trim()
    $started = (& kubectl get pod openbao-0 -n secrets -o jsonpath='{.status.containerStatuses[0].started}' 2>$null | Out-String).Trim()

    # We only need the container to be started. Ready will stay false until we unseal.
    if ($phase -eq 'Running' -and ($started -eq 'true' -or $containerReady -eq 'true' -or $containerReady -eq 'false')) {
        $ready = $true
        break
    }
    Start-Sleep -Seconds 2
}

if (-not $ready) {
    & kubectl describe pod openbao-0 -n secrets
    throw 'openbao-0 did not reach Running state. Check its PVC and pod events.'
}

Write-Host 'openbao-0 is Running (still sealed – will unseal next).' -ForegroundColor DarkCyan

Write-Host '[4/6] Checking TLS, initialization and stored recovery material...' -ForegroundColor Cyan
$statusText = Invoke-Bao -BaoArgs @('status', '-format=json') -AllowNonZero
# bao status returns exit 2 when sealed – still valid JSON
try {
    $status = $statusText | ConvertFrom-Json
}
catch {
    throw "OpenBao status was not valid JSON. CLI output:`n$statusText"
}

if (-not $status.initialized) {
    $initText = Invoke-Bao -BaoArgs @('operator', 'init', '-key-shares=1', '-key-threshold=1', '-format=json')
    $init = $initText | ConvertFrom-Json
    New-Item -ItemType Directory -Path $keyDir -Force | Out-Null
    $init | ConvertTo-Json -Depth 6 | Set-Content -Path $keyFile -Encoding utf8
    Write-Warning "OpenBao recovery material saved OUTSIDE the repository: $keyFile. Move it to a password manager and protect it."
} else {
    if (-not (Test-Path $keyFile)) {
        throw "OpenBao is initialized but recovery material is missing at $keyFile. Do not delete the PVC; restore the original recovery key and root token."
    }
    $init = Get-Content $keyFile -Raw | ConvertFrom-Json
}

if (-not $init.unseal_keys_b64 -or -not $init.root_token) {
    throw 'The OpenBao recovery file is missing the unseal key or root token.'
}
$unsealKey = [string]$init.unseal_keys_b64[0]
$rootToken = [string]$init.root_token

Write-Host '[5/6] Unsealing OpenBao if required...' -ForegroundColor Cyan
$statusText = Invoke-Bao -BaoArgs @('status', '-format=json') -AllowNonZero
$status = $statusText | ConvertFrom-Json
if ($status.sealed) {
    $null = Invoke-Bao -BaoArgs @('operator', 'unseal', $unsealKey)
}
$statusText = Invoke-Bao -BaoArgs @('status', '-format=json') -AllowNonZero
$status = $statusText | ConvertFrom-Json
if ($status.sealed -or -not $status.initialized) { throw 'OpenBao did not reach initialized and unsealed state.' }
& kubectl wait --for=condition=Ready pod/openbao-0 -n secrets --timeout=120s
if ($LASTEXITCODE -ne 0) { throw 'OpenBao did not become Ready after unsealing.' }

Write-Host '[6/6] Enabling KV v2 and installing least-privilege policy...' -ForegroundColor Cyan
$mountsText = Invoke-Bao -BaoArgs @('secrets', 'list', '-format=json') -Token $rootToken
$mounts = $mountsText | ConvertFrom-Json
if (-not $mounts.PSObject.Properties['secret/']) {
    $null = Invoke-Bao -BaoArgs @('secrets', 'enable', '-path=secret', '-version=2', 'kv') -Token $rootToken
}

$policy = (Get-Content .\security\policies\platform-api.hcl -Raw).TrimStart([char]0xFEFF)
$policy | & kubectl exec -i -n secrets openbao-0 -- env `
    'BAO_ADDR=https://127.0.0.1:8200' `
    'BAO_CACERT=/openbao/tls/tls.crt' `
    "BAO_TOKEN=$rootToken" `
    bao policy write platform-api - | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not write the platform-api policy.' }

Write-Host 'Seeding the API runtime secret from the temporary Kubernetes staging Secret...' -ForegroundColor Cyan
$stagingText = (& kubectl get secret platform-api-secrets -n platform -o json 2>$null | Out-String).Trim()
$runtimeKeys = @(
    'DATABASE_URL', 'REDIS_URL', 'JWT_SECRET',
    'BOOTSTRAP_ADMIN_USERNAME', 'BOOTSTRAP_ADMIN_EMAIL', 'BOOTSTRAP_ADMIN_PASSWORD'
)
if ($stagingText) {
    $staging = $stagingText | ConvertFrom-Json
    $kvArgs = @('kv', 'put', 'secret/platform/runtime')
    foreach ($name in $runtimeKeys) {
        $encoded = $staging.data.$name
        if (-not $encoded) { throw "Staging Secret platform-api-secrets is missing key $name." }
        $value = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
        $kvArgs += "$name=$value"
    }
    $null = Invoke-Bao -BaoArgs $kvArgs -Token $rootToken
} else {
    # Re-runs may have no staging Secret because it is deleted after seeding.
    $null = Invoke-Bao -BaoArgs @('kv', 'get', '-format=json', 'secret/platform/runtime') -Token $rootToken
}

Write-Host 'Configuring AppRole authentication for the platform API...' -ForegroundColor Cyan
$authText = Invoke-Bao -BaoArgs @('auth', 'list', '-format=json') -Token $rootToken
$authMethods = $authText | ConvertFrom-Json
if (-not $authMethods.PSObject.Properties['approle/']) {
    $null = Invoke-Bao -BaoArgs @('auth', 'enable', 'approle') -Token $rootToken
}
$null = Invoke-Bao -BaoArgs @(
    'write', 'auth/approle/role/platform-api',
    'token_policies=platform-api', 'token_ttl=1h', 'token_max_ttl=4h',
    'secret_id_ttl=0', 'secret_id_num_uses=0'
) -Token $rootToken
$roleText = Invoke-Bao -BaoArgs @('read', '-format=json', 'auth/approle/role/platform-api/role-id') -Token $rootToken
$roleId = [string](($roleText | ConvertFrom-Json).data.role_id)
$previousRoleId = $null
$previousSecretId = $null
$previousAuthText = (& kubectl get secret platform-api-openbao-auth -n platform -o json 2>$null | Out-String).Trim()
if ($previousAuthText) {
    $previousAuth = $previousAuthText | ConvertFrom-Json
    if ($previousAuth.data.role_id) {
        $previousRoleId = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($previousAuth.data.role_id))
    }
    if ($previousAuth.data.secret_id) {
        $previousSecretId = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($previousAuth.data.secret_id))
    }
}
$secretIdText = Invoke-Bao -BaoArgs @('write', '-f', '-format=json', 'auth/approle/role/platform-api/secret-id') -Token $rootToken
$secretId = [string](($secretIdText | ConvertFrom-Json).data.secret_id)
if (-not $roleId -or -not $secretId) { throw 'OpenBao did not return AppRole credentials.' }

$authManifest = & kubectl create secret generic platform-api-openbao-auth -n platform `
    "--from-literal=role_id=$roleId" "--from-literal=secret_id=$secretId" `
    --dry-run=client -o yaml
if ($LASTEXITCODE -ne 0 -or -not $authManifest) { throw 'Could not create the API AppRole Secret manifest.' }
$authManifest | & kubectl apply -f - | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not apply platform-api-openbao-auth.' }

# Revoke the previous SecretID only after the replacement is safely stored.
if ($previousSecretId -and $previousRoleId -eq $roleId) {
    try {
        $lookupText = Invoke-Bao -BaoArgs @(
            'write', '-format=json', 'auth/approle/role/platform-api/secret-id/lookup',
            "secret_id=$previousSecretId"
        ) -Token $rootToken
        $oldAccessor = [string](($lookupText | ConvertFrom-Json).data.secret_id_accessor)
        if ($oldAccessor) {
            $null = Invoke-Bao -BaoArgs @(
                'write', 'auth/approle/role/platform-api/secret-id/destroy',
                "secret_id_accessor=$oldAccessor"
            ) -Token $rootToken
        }
    } catch {
        Write-Warning 'The previous AppRole SecretID could not be revoked automatically; review AppRole SecretID accessors.'
    }
}

if ($stagingText) {
    & kubectl delete secret platform-api-secrets -n platform --ignore-not-found
    if ($LASTEXITCODE -ne 0) { throw 'Could not remove the temporary runtime-secret staging Secret.' }
}
$apiDeploymentText = (& kubectl get deployment platform-api -n platform -o json 2>$null | Out-String).Trim()
if ($apiDeploymentText) {
    $apiDeployment = $apiDeploymentText | ConvertFrom-Json
    $apiEnvNames = @($apiDeployment.spec.template.spec.containers[0].env | ForEach-Object { $_.name })
    if ($apiEnvNames -contains 'OPENBAO_ROLE_ID') {
        & kubectl rollout restart deployment/platform-api -n platform
        if ($LASTEXITCODE -ne 0) { throw 'Could not restart the AppRole-enabled API after credential rotation.' }
    }
}
Write-Host 'OpenBao initialized, unsealed, TLS-verified, KV v2 enabled, read-only policy installed, and API AppRole provisioned.' -ForegroundColor Green
& kubectl get pods,services,pvc -n secrets