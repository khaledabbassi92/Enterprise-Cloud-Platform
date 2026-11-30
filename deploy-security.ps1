
$ErrorActionPreference = "Stop"

Write-Host "`n======================================" -ForegroundColor Cyan
Write-Host " ENTERPRISE PLATFORM SECURITY DEPLOY" -ForegroundColor Cyan
Write-Host "======================================"

# 1. Validate working directory
if (-not (Test-Path ".\platform\api\Dockerfile")) {
    throw "Run this script from the enterprise-cloud-platform project root."
}

# 2. Validate Kubernetes
kubectl get namespace platform | Out-Null

if ($LASTEXITCODE -ne 0) {
    throw "Kubernetes namespace platform is unavailable."
}

kubectl apply -f .\security\namespaces.yaml
if ($LASTEXITCODE -ne 0) { throw "Could not apply security namespace labels." }

# 3. Read existing PostgreSQL connection string
Write-Host "`n[1/8] Reading existing database configuration..." -ForegroundColor Yellow

$dbEncoded = kubectl get secret platform-secrets `
    -n platform `
    -o jsonpath='{.data.DATABASE_URL}'

if ($LASTEXITCODE -ne 0 -or -not $dbEncoded) {
    throw "Could not read DATABASE_URL from platform-secrets."
}

$databaseUrl = [Text.Encoding]::UTF8.GetString(
    [Convert]::FromBase64String($dbEncoded)
)

$redisUrl = "redis://redis:6379/0"

# 4. Preserve an existing JWT signing secret when possible
Write-Host "`n[2/8] Preparing authentication secrets..." -ForegroundColor Yellow

$existingJwtEncoded = kubectl get secret platform-api-secrets `
    -n platform `
    -o jsonpath='{.data.JWT_SECRET}' 2>$null

if ($LASTEXITCODE -eq 0 -and $existingJwtEncoded) {
    $jwtSecret = [Text.Encoding]::UTF8.GetString(
        [Convert]::FromBase64String($existingJwtEncoded)
    )
    Write-Host "Existing JWT secret preserved."
}
else {
    # Compatible with Windows PowerShell 5.1 / .NET Framework.
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $randomBytes = New-Object byte[] 48
    try {
        $rng.GetBytes($randomBytes)
    }
    finally {
        $rng.Dispose()
    }
    $jwtSecret = [Convert]::ToBase64String($randomBytes)
    Write-Host "New JWT secret generated."
}

# 5. Bootstrap administrator credentials
Write-Host "`n[3/8] Configure initial administrator..." -ForegroundColor Yellow

$adminUsername = "platform-admin"
$adminEmail = Read-Host "Administrator email"

if ($adminEmail -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') {
    throw "Invalid administrator email."
}

$securePassword = Read-Host `
    "Initial administrator password (minimum 12 characters)" `
    -AsSecureString

$pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR(
    $securePassword
)

try {
    $adminPassword = [Runtime.InteropServices.Marshal]::PtrToStringBSTR(
        $pointer
    )
}
finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
}

if ($adminPassword.Length -lt 12) {
    throw "Administrator password must contain at least 12 characters."
}

# 6. Create/update API secret
Write-Host "`n[4/8] Applying Kubernetes secrets..." -ForegroundColor Yellow

kubectl create secret generic platform-api-secrets `
    -n platform `
    --from-literal="DATABASE_URL=$databaseUrl" `
    --from-literal="REDIS_URL=$redisUrl" `
    --from-literal="JWT_SECRET=$jwtSecret" `
    --from-literal="BOOTSTRAP_ADMIN_USERNAME=$adminUsername" `
    --from-literal="BOOTSTRAP_ADMIN_EMAIL=$adminEmail" `
    --from-literal="BOOTSTRAP_ADMIN_PASSWORD=$adminPassword" `
    --dry-run=client -o yaml |
    kubectl apply -f -

if ($LASTEXITCODE -ne 0) {
    throw "Failed to apply platform API secrets."
}

# Clear plaintext password variable
$adminPassword = $null
$securePassword.Dispose()

# 7. Build API image
Write-Host "`n[5/8] Building API Docker image..." -ForegroundColor Yellow

docker build `
    -t enterprise-platform-api:0.2.0 `
    .\platform\api

if ($LASTEXITCODE -ne 0) {
    throw "Docker image build failed."
}

# 8. Load image into existing kind cluster
Write-Host "`n[6/8] Loading image into Kubernetes..." -ForegroundColor Yellow

kind load docker-image enterprise-platform-api:0.2.0 `
    --name enterprise-platform

if ($LASTEXITCODE -ne 0) {
    throw "Could not load API image into kind."
}

# 9. Retire conflicting API manifest
Write-Host "`n[7/8] Applying API deployment..." -ForegroundColor Yellow

kubectl apply -f .\security\rbac\platform-api.yaml
if ($LASTEXITCODE -ne 0) { throw "Could not create the restricted API ServiceAccount." }

if (Test-Path ".\platform\api\api.yaml") {
    if (-not (Test-Path ".\platform\api\api.yaml.legacy-disabled")) {
        Move-Item `
            ".\platform\api\api.yaml" `
            ".\platform\api\api.yaml.legacy-disabled"
    }
}

kubectl apply -f .\platform\api\api-deployment.yaml

if ($LASTEXITCODE -ne 0) {
    throw "API deployment manifest failed."
}

kubectl rollout status deployment/platform-api `
    -n platform `
    --timeout=180s

if ($LASTEXITCODE -ne 0) {
    throw "API rollout failed. Keycloak has NOT been removed."
}

# 10. Apply the remaining local security baseline after the API is healthy.
Write-Host "`nApplying NetworkPolicies and OpenBao..." -ForegroundColor Yellow
kubectl apply -f .\security\networkpolicies.yaml
if ($LASTEXITCODE -ne 0) { throw "NetworkPolicy application failed." }

kubectl apply -f .\security\openbao\openbao.yaml
if ($LASTEXITCODE -ne 0) { throw "OpenBao manifest application failed." }
kubectl rollout status deployment/openbao -n secrets --timeout=120s
if ($LASTEXITCODE -ne 0) { throw "OpenBao rollout failed." }

if (Get-Command openssl -ErrorAction SilentlyContinue) {
    & .\scripts\enable-gateway-tls.ps1
} else {
    Write-Warning "OpenSSL not found; run scripts/enable-gateway-tls.ps1 after installing OpenSSL."
}

# 11. Remove old Keycloak resources only after API rollout succeeds
Write-Host "`nRemoving any remaining legacy Keycloak resources..." -ForegroundColor Yellow

kubectl delete `
    deployment/keycloak `
    service/keycloak `
    configmap/keycloak-realm `
    secret/keycloak-admin `
    -n platform `
    --ignore-not-found

Write-Host "`n======================================" -ForegroundColor Green
Write-Host " SECURITY BASELINE DEPLOYMENT COMPLETED" -ForegroundColor Green
Write-Host "======================================"

Write-Host "`nAPI pods:"
kubectl get pods -n platform -l app=platform-api

Write-Host "`nAPI service:"
kubectl get service platform-api -n platform

Write-Host "`nKeycloak resources:"
kubectl get deployment,service -n platform |
    Select-String "keycloak"
