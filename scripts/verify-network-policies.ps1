#Requires -Version 5.1
<#
.SYNOPSIS
  Verifies network policies for the Enterprise-Cloud-Platform cluster.
  Runs allow and deny TCP tests plus DNS checks, writes an evidence file.
  Exit codes: 0 = all PASS, 1 = at least one FAIL, 2 = INCONCLUSIVE or ERROR present.
#>
[CmdletBinding()]
param(
    [string]$EvidenceDir = (Join-Path $PSScriptRoot "..\evidence\security"),
    [string]$ProbeImage  = "nicolaka/netshoot:latest",
    [int]$WaitSeconds    = 90
)

$ErrorActionPreference = "Continue"
$results = New-Object System.Collections.Generic.List[object]
$runStamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

function Invoke-Kubectl {
    param([string[]]$KArgs)
    $out = & kubectl @KArgs 2>&1
    [pscustomobject]@{
        Code   = $LASTEXITCODE
        Output = (($out | ForEach-Object { "$_" }) -join "`n").Trim()
    }
}

# Distinguish a policy timeout from an actively refused connection.
$probeTemplate = @'
if command -v nc >/dev/null 2>&1; then
  output=$(nc -z -v -w 3 __H__ __P__ 2>&1); rc=$?
  printf '%s\n' "$output"
  if [ "$rc" -eq 0 ]; then echo "PROBE=connected"
  elif printf '%s' "$output" | grep -Eqi 'timed out|timeout'; then echo "PROBE=timeout"
  elif printf '%s' "$output" | grep -Eqi 'refused|reset'; then echo "PROBE=refused"
  else echo "PROBE=unknown"; fi
elif command -v busybox >/dev/null 2>&1; then
  output=$(busybox nc -z -v -w 3 __H__ __P__ 2>&1); rc=$?
  printf '%s\n' "$output"
  if [ "$rc" -eq 0 ]; then echo "PROBE=connected"
  elif printf '%s' "$output" | grep -Eqi 'timed out|timeout'; then echo "PROBE=timeout"
  elif printf '%s' "$output" | grep -Eqi 'refused|reset'; then echo "PROBE=refused"
  else echo "PROBE=unknown"; fi
elif command -v python3 >/dev/null 2>&1; then
  python3 -c "import errno,socket,sys; s=socket.socket(); s.settimeout(3); r=s.connect_ex(('__H__', __P__)); print('PROBE=connected' if r==0 else 'PROBE=timeout' if r in (errno.ETIMEDOUT,10060) else 'PROBE=refused' if r in (errno.ECONNREFUSED,10061) else 'PROBE=unknown'); sys.exit(0 if r==0 else 1)"
else
  echo "PROBE=unavailable"
fi
'@

function Add-Result {
    param($Name, $Expected, $Actual, $Status, $Detail)
    $results.Add([pscustomobject]@{
        Test     = $Name
        Expected = $Expected
        Actual   = $Actual
        Result   = $Status
        Detail   = $Detail
    }) | Out-Null
}

function Test-TcpFromWorkload {
    param([string]$Name, [string]$Ns, [string]$Source, [string]$Target, [int]$Port, [ValidateSet("allow","deny")][string]$Expected)

    $sourceName = ($Source -split "/")[-1]
    $sourceKey = "$Ns/$sourceName"
    if ($Source -notlike "pod/*" -and $workloadReady.ContainsKey($sourceKey) -and -not $workloadReady[$sourceKey]) {
        Add-Result $Name $Expected "unknown" "INCONCLUSIVE" "Source workload $Source is not Ready"
        return
    }

    $snippet = $probeTemplate.Replace('__H__', $Target).Replace('__P__', "$Port")
    $r = Invoke-Kubectl @("exec", "-n", $Ns, $Source, "--", "sh", "-c", $snippet)
    if ($r.Output -match 'PROBE=(connected|timeout|refused|unknown|unavailable)') {
        $probe = $Matches[1]
        if ($probe -in @("refused", "unknown", "unavailable")) {
            Add-Result $Name $Expected "unknown" "INCONCLUSIVE" "TCP result '$probe'; cannot prove policy behavior. $($r.Output)"
            return
        }
        $actual = if ($probe -eq "connected") { "allow" } else { "deny" }
        $status = if ($actual -eq $Expected) { "PASS" } else { "FAIL" }
        Add-Result $Name $Expected $actual $status "probe=$probe target=$Target port=$Port"
        return
    }
    Add-Result $Name $Expected "unknown" "ERROR" ("kubectl exec failed (exit {0}): {1}" -f $r.Code, $r.Output)
}

function Test-DnsFromPod {
    param([string]$Name, [string]$Ns, [string]$Pod, [string]$FqdnHost)
    $r = Invoke-Kubectl @("exec", "-n", $Ns, $Pod, "--", "nslookup", $FqdnHost)
    $escapedHost = [regex]::Escape($FqdnHost)
    $resolvedName = $r.Output -match "(?im)^\s*Name:\s*$escapedHost\s*$"
    $resolvedAddress = $r.Output -match "(?im)^\s*Address:\s*(?!$)(\d{1,3}\.){3}\d{1,3}"
    if ($r.Code -eq 0 -and $resolvedName -and $resolvedAddress -and $r.Output -notmatch "(?i)NXDOMAIN|can't find|not found") {
        Add-Result $Name "allow" "connected" "PASS" $FqdnHost
    } else {
        Add-Result $Name "allow" "unknown" "INCONCLUSIVE" ("DNS lookup did not prove the requested record resolved (exit {0}): {1}" -f $r.Code, $r.Output)
    }
}

function New-ProbePod {
    param([string]$Ns, [string]$Name)

    $delete = Invoke-Kubectl @("delete", "pod", $Name, "-n", $Ns, "--ignore-not-found", "--wait=true")
    if ($delete.Code -ne 0) {
        Write-Host "[DELETE FAILED] $Ns/$Name : $($delete.Output)" -ForegroundColor Red
        return $false
    }

    # Use a complete manifest instead of kubectl run --overrides. This avoids
    # PowerShell/native argument quoting issues that produce Invalid JSON Patch.
    $manifest = @{
        apiVersion = "v1"
        kind = "Pod"
        metadata = @{ name = $Name; namespace = $Ns }
        spec = @{
            restartPolicy = "Never"
            automountServiceAccountToken = $false
            securityContext = @{ runAsNonRoot = $true; runAsUser = 1000; seccompProfile = @{ type = "RuntimeDefault" } }
            containers = @(@{
                name = "probe"
                image = $ProbeImage
                imagePullPolicy = "IfNotPresent"
                command = @("sleep", "3600")
                securityContext = @{ allowPrivilegeEscalation = $false; capabilities = @{ drop = @("ALL") } }
            })
        }
    }

    $tempFile = Join-Path $env:TEMP ("np-probe-{0}.json" -f [guid]::NewGuid().ToString("N"))
    try {
        $json = $manifest | ConvertTo-Json -Depth 20
        $utf8NoBom = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
        [System.IO.File]::WriteAllText($tempFile, $json, $utf8NoBom)
        $create = Invoke-Kubectl @("create", "-f", $tempFile)
        if ($create.Code -ne 0) {
            Write-Host "[CREATE FAILED] $Ns/$Name : $($create.Output)" -ForegroundColor Red
            return $false
        }
        $wait = Invoke-Kubectl @("wait", "--for=condition=Ready", "pod/$Name", "-n", $Ns, "--timeout=${WaitSeconds}s")
        if ($wait.Code -eq 0) {
            Write-Host "[READY] $Ns/$Name" -ForegroundColor Green
            return $true
        }
        $describe = Invoke-Kubectl @("describe", "pod", $Name, "-n", $Ns)
        Write-Host "[NOT READY] $Ns/$Name diagnostics:" -ForegroundColor Yellow
        Write-Host $describe.Output
        return $false
    }
    finally {
        if (Test-Path $tempFile) { Remove-Item $tempFile -Force }
    }
}

function Remove-ProbePod {
    param([string]$Ns, [string]$Name)
    Invoke-Kubectl @("delete", "pod", $Name, "-n", $Ns, "--ignore-not-found", "--wait=false") | Out-Null
    Write-Host "[CLEANED] $Ns/$Name"
}

# ---------- 1. Required policies ----------
Write-Host "`n========== REQUIRED POLICIES =========="
$required = @(
    "platform/platform-default-deny", "platform/platform-allow-dns", "platform/gateway-ingress",
    "platform/gateway-to-api", "platform/api-from-gateway", "platform/api-to-data-services",
    "platform/postgres-from-api", "platform/redis-from-api",
    "secrets/secrets-default-deny", "secrets/secrets-allow-dns", "secrets/openbao-from-api"
)
foreach ($item in $required) {
    $ns, $pol = $item.Split("/")
    $r = Invoke-Kubectl @("get", "networkpolicy", $pol, "-n", $ns, "-o", "name")
    if ($r.Code -eq 0) {
        Write-Host "[FOUND]   $item"
        Add-Result "Policy exists: $item" "present" "present" "PASS" ""
    } else {
        Write-Host "[MISSING] $item"
        Add-Result "Policy exists: $item" "present" "missing" "FAIL" $r.Output
    }
}

# ---------- 2. Workload readiness ----------
Write-Host "`n========== WORKLOAD READINESS =========="
$workloads = @(
    @{Ns="platform"; Ref="deploy/platform-api"},
    @{Ns="platform"; Ref="deploy/platform-gateway"},
    @{Ns="platform"; Ref="statefulset/postgres"},
    @{Ns="platform"; Ref="deployment/redis"},
    @{Ns="secrets";  Ref="statefulset/openbao"}
)
$workloadReady = @{}
foreach ($w in $workloads) {
    $r = Invoke-Kubectl @("rollout", "status", $w.Ref, "-n", $w.Ns, "--timeout=60s")
    $label = $w.Ref.Split("/")[1]
    $workloadReady["$($w.Ns)/$label"] = ($r.Code -eq 0)
    if ($r.Code -eq 0) {
        Write-Host "[READY] $label"
        Add-Result "Ready: $label" "ready" "ready" "PASS" ""
    } else {
        Write-Host "[NOT READY] $label"
        Add-Result "Ready: $label" "ready" "not ready" "FAIL" $r.Output
    }
}

# ---------- 3. Test pods ----------
Write-Host "`n========== TEST PODS =========="
$pods = @(
    @{Ns="platform"; Name="np-test-platform"},
    @{Ns="default";  Name="np-test-default"},
    @{Ns="secrets";  Name="np-test-secrets"}
)
$readyPods = @{}
try {
    foreach ($p in $pods) {
        $ok = New-ProbePod -Ns $p.Ns -Name $p.Name
        $readyPods["$($p.Ns)/$($p.Name)"] = $ok
        Write-Host ("[{0}] {1}/{2}" -f ($(if ($ok) {"READY"} else {"NOT READY"}), $p.Ns, $p.Name))
        if (-not $ok) {
            Add-Result "Probe pod ready: $($p.Ns)/$($p.Name)" "ready" "not ready" "INCONCLUSIVE" "Tests requiring this probe pod will be skipped"
        }
    }

    # ---------- 4. DNS ----------
    Write-Host "`n========== DNS TESTS =========="
    if ($readyPods["platform/np-test-platform"]) {
        Test-DnsFromPod "DNS: platform pod -> platform-api" "platform" "np-test-platform" "platform-api.platform.svc.cluster.local"
        Test-DnsFromPod "DNS: platform pod -> postgres"     "platform" "np-test-platform" "postgres.platform.svc.cluster.local"
    }
    if ($readyPods["secrets/np-test-secrets"]) {
        Test-DnsFromPod "DNS: secrets pod -> openbao" "secrets" "np-test-secrets" "openbao.secrets.svc.cluster.local"
    }

    # ---------- 5. Allowed traffic (from real workloads) ----------
    Write-Host "`n========== ALLOWED TRAFFIC =========="
    Test-TcpFromWorkload "Allow: gateway -> API"        "platform" "deploy/platform-gateway" "platform-api.platform.svc.cluster.local" 8000 "allow"
    Test-TcpFromWorkload "Allow: API -> PostgreSQL"     "platform" "deploy/platform-api"     "postgres.platform.svc.cluster.local"            5432 "allow"
    Test-TcpFromWorkload "Allow: API -> Redis"          "platform" "deploy/platform-api"     "redis.platform.svc.cluster.local"               6379 "allow"
    Test-TcpFromWorkload "Allow: API -> OpenBao"        "platform" "deploy/platform-api"     "openbao.secrets.svc.cluster.local"              8200 "allow"

    # ---------- 6. Denied traffic (from test pods) ----------
    Write-Host "`n========== DENIED TRAFFIC =========="
    # Negative paths that must remain blocked even between trusted workloads.
    Test-TcpFromWorkload "Deny: gateway -> PostgreSQL" "platform" "deploy/platform-gateway" "postgres.platform.svc.cluster.local" 5432 "deny"
    Test-TcpFromWorkload "Deny: PostgreSQL -> API" "platform" "statefulset/postgres" "platform-api.platform.svc.cluster.local" 8000 "deny"
    Test-TcpFromWorkload "Deny: API -> gateway" "platform" "deploy/platform-api" "platform-gateway.platform.svc.cluster.local" 8443 "deny"

    if ($readyPods["platform/np-test-platform"]) {
        Test-TcpFromWorkload "Deny: untrusted platform pod -> API" "platform" "pod/np-test-platform" "platform-api.platform.svc.cluster.local" 8000 "deny"
        Test-TcpFromWorkload "Deny: untrusted platform pod -> PostgreSQL" "platform" "pod/np-test-platform" "postgres.platform.svc.cluster.local" 5432 "deny"
        Test-TcpFromWorkload "Deny: untrusted platform pod -> Redis" "platform" "pod/np-test-platform" "redis.platform.svc.cluster.local" 6379 "deny"
        Test-TcpFromWorkload "Deny: untrusted platform pod -> OpenBao" "platform" "pod/np-test-platform" "openbao.secrets.svc.cluster.local" 8200 "deny"
        Test-TcpFromWorkload "Deny: untrusted platform pod -> gateway" "platform" "pod/np-test-platform" "platform-gateway.platform.svc.cluster.local" 8443 "deny"
    }

    if ($readyPods["default/np-test-default"]) {
        Test-TcpFromWorkload "Deny: default ns -> PostgreSQL" "default" "pod/np-test-default" "postgres.platform.svc.cluster.local"            5432 "deny"
        Test-TcpFromWorkload "Deny: default ns -> Redis"      "default" "pod/np-test-default" "redis.platform.svc.cluster.local"               6379 "deny"
        Test-TcpFromWorkload "Deny: default ns -> OpenBao"    "default" "pod/np-test-default" "openbao.secrets.svc.cluster.local"              8200 "deny"
        Test-TcpFromWorkload "Deny: default ns -> API"        "default" "pod/np-test-default" "platform-api.platform.svc.cluster.local"        8000 "deny"
    }
    if ($readyPods["secrets/np-test-secrets"]) {
        Test-TcpFromWorkload "Deny: secrets ns -> PostgreSQL" "secrets" "pod/np-test-secrets" "postgres.platform.svc.cluster.local"            5432 "deny"
    }
}
finally {
    Write-Host "`n========== TEST POD CLEANUP =========="
    foreach ($p in $pods) { Remove-ProbePod -Ns $p.Ns -Name $p.Name }
}

# ---------- 7. Summary and evidence ----------
Write-Host "`n========== FINAL RESULTS =========="
$results | Format-Table Test, Expected, Actual, Result -AutoSize | Out-String | Write-Host

$pass  = ($results | Where-Object Result -eq "PASS").Count
$fail  = ($results | Where-Object Result -eq "FAIL").Count
$other = ($results | Where-Object { $_.Result -in @("INCONCLUSIVE","ERROR") }).Count

if (-not (Test-Path $EvidenceDir)) { New-Item -ItemType Directory -Path $EvidenceDir | Out-Null }
$evidence = Join-Path $EvidenceDir "network-policy-tests.md"

$lines = @(
    "# Network Policy Verification",
    "",
    "Run: $runStamp",
    "Probe image: $ProbeImage",
    "",
    "Summary: $pass PASS, $fail FAIL, $other INCONCLUSIVE/ERROR",
    "",
    "| Test | Expected | Actual | Result | Detail |",
    "|------|----------|--------|--------|--------|"
)
foreach ($r in $results) {
    $lines += "| $($r.Test) | $($r.Expected) | $($r.Actual) | $($r.Result) | $($r.Detail) |"
}
$lines | Set-Content -Path $evidence -Encoding UTF8
Write-Host "`nEvidence written: $evidence"

if ($fail -gt 0)          { Write-Host "RESULT: FAIL ($fail failing)"; exit 1 }
if ($other -gt 0)         { Write-Host "RESULT: INCOMPLETE ($other inconclusive or errored)"; exit 2 }
Write-Host "RESULT: ALL PASS"; exit 0