$ErrorActionPreference = "Stop"

$openssl = Get-Command openssl -ErrorAction SilentlyContinue
if (-not $openssl) {
    throw "OpenSSL is required for local self-signed TLS generation. Install OpenSSL or use Git for Windows and reopen PowerShell."
}

$temp = Join-Path $env:TEMP ("enterprise-platform-tls-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $temp | Out-Null
$conf = Join-Path $temp "openssl.cnf"
$key = Join-Path $temp "tls.key"
$cert = Join-Path $temp "tls.crt"

@"
[req]
distinguished_name = dn
x509_extensions = v3_req
prompt = no
[dn]
CN = localhost
[v3_req]
subjectAltName = @alt_names
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
[alt_names]
DNS.1 = localhost
DNS.2 = gateway.local
DNS.3 = platform-gateway
DNS.4 = platform-gateway.platform.svc
DNS.5 = platform-gateway.platform.svc.cluster.local
IP.1 = 127.0.0.1
"@ | Set-Content -Path $conf -Encoding ascii

try {
    & $openssl.Source req -x509 -nodes -days 365 -newkey rsa:3072 -keyout $key -out $cert -config $conf
    if ($LASTEXITCODE -ne 0) { throw "OpenSSL certificate generation failed" }

    kubectl create secret tls platform-gateway-tls -n platform --cert=$cert --key=$key --dry-run=client -o yaml |
        kubectl apply -f -
    if ($LASTEXITCODE -ne 0) { throw "Could not create the gateway TLS Secret" }

    kubectl apply -f .\platform\gateway\gateway.yaml
    if ($LASTEXITCODE -ne 0) { throw "Could not apply the TLS-enabled gateway" }

    kubectl rollout status deployment/platform-gateway -n platform --timeout=120s
    Write-Host "Gateway TLS is enabled. Local NodePort HTTPS endpoint: https://localhost:8443"
    Write-Host "The certificate is self-signed; browsers/clients must trust it explicitly."
}
finally {
    Remove-Item -Path $temp -Recurse -Force -ErrorAction SilentlyContinue
}
