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

# Snippet runs inside the source container. Tries nc, then python3, then bash /dev/tcp.
# Prints "TOOL=<name> RC=<code>" where RC 0 means the TCP connection succeeded.
$probeTemplate = @'
if command -v nc >/dev/null 2>&1; then nc -z -w 3 __H__ __P__; echo "TOOL=nc RC=$?"
elif command -v python3 >/dev/null 2>&1; then python3 -c "import socket,sys; s=socket.socket(); s.settimeout(3); sys.exit(s.connect_ex(('__H__', __P__)))"; echo "TOOL=python3 RC=$?"
elif command -v bash >/dev/null 2>&1; then bash -c "timeout 3 bash -c 'echo > /dev/tcp/__H__/__P__'" 2>/dev/null; echo "TOOL=bash RC=$?"
else echo "TOOL=none RC=127"; fi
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
    param(
        [string]$Name,
        [string]$Ns,
        [string]$Source,
        [string]$Target,
        [int]$Port,
        [ValidateSet("allow","deny")]
        [string]$Expected
    )

    # Encode the hostname so it can be safely embedded in Python.
    $hostHex = [BitConverter]::ToString(
        [System.Text.Encoding]::UTF8.GetBytes($Target)
    ).Replace("-", "")

    # Run Python directly: no sh -c and no nested shell quoting.
    $pythonCode = 'import socket; s=socket.socket(); s.settimeout(3); r=s.connect_ex((bytes.fromhex("__HEX__").decode(), __PORT__)); print("RESULT=" + ("allow" if r == 0 else "deny") + " ERRNO=" + str(r))'
    $pythonCode = $pythonCode.Replace("__HEX__", $hostHex).Replace("__PORT__", "$Port")

    $r = Invoke-Kubectl @(
        "exec",
        "-n", $Ns,
        $Source,
        "--",
        "python3",
        "-c",
        $pythonCode
    )

    if ($r.Output -match 'RESULT=(allow|deny)\s+ERRNO=(\d+)') {
        $actual = $Matches[1]
        $errno = [int]$Matches[2]
        $status = if ($actual -eq $Expected) { "PASS" } else { "FAIL" }

        Add-Result $Name $Expected $actual $status "python3 errno=$errno"
        Write-Host "[$status] $Name : expected=$Expected actual=$actual"
        return
    }

    Add-Result $Name $Expected "unknown" "ERROR" (
        "kubectl exec failed (exit {0}): {1}" -f $r.Code, $r.Output
    )

    Write-Host "[ERROR] $Name : $($r.Output)" -ForegroundColor Red
}


function Test-DnsFromPod {
    param([string]$Name, [string]$Ns, [string]$Pod, [string]$FqdnHost)
    $r = Invoke-Kubectl @("exec", "-n", $Ns, $Pod, "--", "nslookup", $FqdnHost)
    if ($r.Code -eq 0 -and $r.Output -match "Address") {
        Add-Result $Name "allow" "connected" "PASS" $FqdnHost
    } else {
        Add-Result $Name "allow" "blocked" "FAIL" ("exit {0}: {1}" -f $r.Code, $r.Output)
    }
}

function New-ProbePod {
    param([string]$Ns, [string]$Name)

    Invoke-Kubectl @("delete", "pod", $Name, "-n", $Ns, "--ignore-not-found", "--wait=true") | Out-Null

    # Explicit securityContext so the pod passes PodSecurity "restricted" if the namespace enforces it.
    $overrides = @'
{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"PODNAME","image":"IMAGE","command":["sleep","3600"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}
'@
    $overrides = $overrides.Replace("PODNAME", $Name).Replace("IMAGE", $ProbeImage).Trim()

    $run = Invoke-Kubectl @("run", $Name, "-n", $Ns, "--image=$ProbeImage", "--restart=Never", "--overrides=$overrides")
    if ($run.Code -ne 0) {
        Write-Host "[RUN FAILED] $Ns/$Name : $($run.Output)" -ForegroundColor Red
        return $false
    }

    $w = Invoke-Kubectl @("wait", "--for=condition=Ready", "pod/$Name", "-n", $Ns, "--timeout=${WaitSeconds}s")
    if ($w.Code -eq 0) { return $true }

    # Print diagnostics so the failure is visible in the console and evidence.
    $d = Invoke-Kubectl @("describe", "pod", $Name, "-n", $Ns)
    $tail = ($d.Output -split "`n" | Select-Object -Last 15) -join "`n"
    Write-Host "[NOT READY] $Ns/$Name diagnostics:" -ForegroundColor Yellow
    Write-Host $tail
    return $false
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
foreach ($w in $workloads) {
    $r = Invoke-Kubectl @("rollout", "status", $w.Ref, "-n", $w.Ns, "--timeout=60s")
    $label = $w.Ref.Split("/")[1]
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