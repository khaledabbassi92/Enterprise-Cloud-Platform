
#Requires -Version 5.1
<#
.SYNOPSIS
  Verifies Enterprise-Cloud-Platform Kubernetes network policies.
.DESCRIPTION
  Tests policy existence, workload readiness, DNS, allowed traffic and
  denied traffic using dedicated Netshoot pods.
  Exit codes: 0 = all PASS, 1 = FAIL, 2 = ERROR/INCONCLUSIVE.
#>

[CmdletBinding()]
param(
    [string]$EvidenceDir = (Join-Path $PSScriptRoot "..\..\evidence\security"),
    [string]$ProbeImage = "nicolaka/netshoot:latest",
    [int]$WaitSeconds = 120
)

$ErrorActionPreference = "Continue"
$script:Results = [System.Collections.Generic.List[object]]::new()
$script:Kubectl = (Get-Command kubectl -ErrorAction Stop).Source
$RunStamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

function Invoke-Kubectl {
    param([string[]]$KArgs)

    $output = & $script:Kubectl @KArgs 2>&1
    $code = $LASTEXITCODE

    [pscustomobject]@{
        Code = $code
        Output = (($output | ForEach-Object { "$_" }) -join "`n").Trim()
    }
}

function Add-Result {
    param(
        [string]$Name,
        [string]$Expected,
        [string]$Actual,
        [string]$Status,
        [string]$Detail = ""
    )

    $script:Results.Add([pscustomobject]@{
        Test = $Name
        Expected = $Expected
        Actual = $Actual
        Result = $Status
        Detail = ($Detail -replace '[\r\n|]+', ' ').Trim()
    }) | Out-Null

    $color = switch ($Status) {
        "PASS" { "Green" }
        "FAIL" { "Red" }
        default { "Yellow" }
    }

    Write-Host "[$Status] $Name : expected=$Expected actual=$Actual" -ForegroundColor $color
}

function New-ProbePod {
    param(
        [string]$Namespace,
        [string]$Name,
        [hashtable]$Labels = @{}
    )

    Write-Host "Creating probe $Namespace/$Name..."

    $delete = Invoke-Kubectl @(
        "delete", "pod", $Name,
        "-n", $Namespace,
        "--ignore-not-found=true",
        "--wait=true",
        "--timeout=30s"
    )

    if ($delete.Code -ne 0) {
        Add-Result "Probe creation: $Namespace/$Name" "running" "unknown" "ERROR" $delete.Output
        return $false
    }

    $podLabels = @{
        "network-policy-test" = "true"
        "app.kubernetes.io/managed-by" = "network-policy-verifier"
    }

    foreach ($key in $Labels.Keys) {
        $podLabels[$key] = $Labels[$key]
    }

    # Readiness intentionally fails. This keeps selector-matched probe pods
    # out of Kubernetes Service endpoints while still allowing kubectl exec.
    $manifest = @{
        apiVersion = "v1"
        kind = "Pod"
        metadata = @{
            name = $Name
            namespace = $Namespace
            labels = $podLabels
        }
        spec = @{
            restartPolicy = "Never"
            securityContext = @{
                runAsNonRoot = $true
                runAsUser = 1000
                runAsGroup = 1000
                seccompProfile = @{
                    type = "RuntimeDefault"
                }
            }
            containers = @(
                @{
                    name = "probe"
                    image = $ProbeImage
                    imagePullPolicy = "IfNotPresent"
                    command = @("sh", "-c", "sleep 3600")
                    readinessProbe = @{
                        exec = @{
                            command = @("sh", "-c", "exit 1")
                        }
                        initialDelaySeconds = 1
                        periodSeconds = 5
                        failureThreshold = 1
                    }
                    securityContext = @{
                        allowPrivilegeEscalation = $false
                        capabilities = @{
                            drop = @("ALL")
                        }
                    }
                    resources = @{
                        requests = @{
                            cpu = "10m"
                            memory = "16Mi"
                        }
                        limits = @{
                            cpu = "100m"
                            memory = "128Mi"
                        }
                    }
                }
            )
        }
    }

    $tempFile = Join-Path ([System.IO.Path]::GetTempPath()) (
        "np-probe-" + [guid]::NewGuid().ToString("N") + ".json"
    )

    try {
        $manifest |
            ConvertTo-Json -Depth 20 |
            Set-Content -LiteralPath $tempFile -Encoding UTF8

        $apply = Invoke-Kubectl @("apply", "-f", $tempFile)

        if ($apply.Code -ne 0) {
            Add-Result "Probe creation: $Namespace/$Name" "running" "not-created" "ERROR" $apply.Output
            return $false
        }
    }
    finally {
        Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
    }

    $deadline = (Get-Date).AddSeconds($WaitSeconds)

    while ((Get-Date) -lt $deadline) {
        $get = Invoke-Kubectl @(
            "get", "pod", $Name,
            "-n", $Namespace,
            "-o", "json"
        )

        if ($get.Code -eq 0 -and $get.Output) {
            try {
                $pod = $get.Output | ConvertFrom-Json

                $container = @($pod.status.containerStatuses) |
                    Where-Object { $_.name -eq "probe" } |
                    Select-Object -First 1

                if (
                    $pod.status.phase -eq "Running" -and
                    $container -and
                    $container.state.running
                ) {
                    Add-Result "Probe creation: $Namespace/$Name" `
                        "running" "running" "PASS" `
                        "Readiness intentionally disabled."
                    return $true
                }

                if ($pod.status.phase -in @("Failed", "Succeeded")) {
                    break
                }
            }
            catch {
                # Continue polling while Kubernetes publishes status.
            }
        }

        Start-Sleep -Seconds 2
    }

    $describe = Invoke-Kubectl @(
        "describe", "pod", $Name, "-n", $Namespace
    )

    Add-Result "Probe creation: $Namespace/$Name" `
        "running" "not-running" "ERROR" $describe.Output

    return $false
}

function Test-Dns {
    param(
        [string]$Name,
        [string]$Namespace,
        [string]$Pod,
        [string]$HostName
    )

    $r = Invoke-Kubectl @(
        "exec", "-n", $Namespace,
        "pod/$Pod", "--",
        "nslookup", $HostName
    )

    if ($r.Code -eq 0 -and $r.Output -match "(?im)Address:\s*\d") {
        Add-Result $Name "resolve" "resolved" "PASS" $HostName
    }
    else {
        Add-Result $Name "resolve" "not-resolved" "FAIL" (
            "exit=$($r.Code); $($r.Output)"
        )
    }
}

function Test-Tcp {
    param(
        [string]$Name,
        [string]$Namespace,
        [string]$SourcePod,
        [string]$Target,
        [int]$Port,
        [ValidateSet("allow", "deny")]
        [string]$Expected
    )

    # Netshoot provides nc. Verbose output lets us distinguish a dropped
    # connection (timeout) from a reachable host with a closed port.
    $r = Invoke-Kubectl @(
        "exec", "-n", $Namespace,
        "pod/$SourcePod", "--",
        "nc", "-z", "-v", "-w", "4",
        $Target, "$Port"
    )

    if ($r.Code -eq 0) {
        $actual = "allow"
    }
    elseif (
        $r.Output -match '(?i)timed out|operation timed out|i/o timeout'
    ) {
        $actual = "deny"
    }
    elseif (
        $r.Output -match '(?i)connection refused|actively refused'
    ) {
        $actual = "reject"
    }
    elseif (
        $r.Output -match '(?i)bad address|name or service not known|temporary failure in name resolution|no such host|executable file not found|unable to upgrade connection|container not found|pod not found'
    ) {
        Add-Result $Name $Expected "unknown" "ERROR" (
            "exit=$($r.Code); $($r.Output)"
        )
        return
    }
    else {
        Add-Result $Name $Expected "unknown" "ERROR" (
            "exit=$($r.Code); $($r.Output)"
        )
        return
    }

    $status = if ($actual -eq $Expected) { "PASS" } else { "FAIL" }

    Add-Result $Name $Expected $actual $status (
        "nc exit=$($r.Code); $($r.Output)"
    )
}

function Remove-ProbePod {
    param(
        [string]$Namespace,
        [string]$Name
    )

    $r = Invoke-Kubectl @(
        "delete", "pod", $Name,
        "-n", $Namespace,
        "--ignore-not-found=true",
        "--wait=false"
    )

    if ($r.Code -ne 0) {
        Write-Warning "Cleanup failed for $Namespace/$Name : $($r.Output)"
    }
    else {
        Write-Host "[CLEANED] $Namespace/$Name"
    }
}

try {
    # ------------------------------------------------------------
    # 1. Required NetworkPolicies
    # ------------------------------------------------------------

    Write-Host "`n========== REQUIRED POLICIES =========="

    $required = @(
        "platform/platform-default-deny",
        "platform/platform-allow-dns",
        "platform/gateway-ingress",
        "platform/gateway-to-api",
        "platform/api-from-gateway",
        "platform/api-to-data-services",
        "platform/postgres-from-api",
        "platform/redis-from-api",
        "secrets/secrets-default-deny",
        "secrets/secrets-allow-dns",
        "secrets/openbao-from-api"
    )

    foreach ($item in $required) {
        $parts = $item.Split("/")
        $namespace = $parts[0]
        $policy = $parts[1]

        $r = Invoke-Kubectl @(
            "get", "networkpolicy", $policy,
            "-n", $namespace, "-o", "name"
        )

        if ($r.Code -eq 0) {
            Add-Result "Policy exists: $item" "present" "present" "PASS"
        }
        else {
            Add-Result "Policy exists: $item" "present" "missing" "FAIL" $r.Output
        }
    }

    # ------------------------------------------------------------
    # 2. Workload readiness
    # ------------------------------------------------------------

    Write-Host "`n========== WORKLOAD READINESS =========="

    $workloads = @(
        @{ Namespace = "platform"; Ref = "deployment/platform-api" },
        @{ Namespace = "platform"; Ref = "deployment/platform-gateway" },
        @{ Namespace = "platform"; Ref = "statefulset/postgres" },
        @{ Namespace = "platform"; Ref = "deployment/redis" },
        @{ Namespace = "secrets"; Ref = "statefulset/openbao" }
    )

    foreach ($workload in $workloads) {
        $r = Invoke-Kubectl @(
            "rollout", "status", $workload.Ref,
            "-n", $workload.Namespace,
            "--timeout=60s"
        )

        $name = $workload.Ref.Split("/")[1]

        if ($r.Code -eq 0) {
            Add-Result "Ready: $name" "ready" "ready" "PASS"
        }
        else {
            Add-Result "Ready: $name" "ready" "not-ready" "FAIL" $r.Output
        }
    }

    # ------------------------------------------------------------
    # 3. Dedicated test pods
    # ------------------------------------------------------------

    Write-Host "`n========== TEST PODS =========="

    $probeSpecs = @(
        @{
            Namespace = "platform"
            Name = "np-test-gateway"
            Labels = @{ app = "platform-gateway" }
        },
        @{
            Namespace = "platform"
            Name = "np-test-api"
            Labels = @{ app = "platform-api" }
        },
        @{
            Namespace = "default"
            Name = "np-test-default"
            Labels = @{}
        },
        @{
            Namespace = "secrets"
            Name = "np-test-secrets"
            Labels = @{}
        }
    )

    $ready = @{}

    foreach ($spec in $probeSpecs) {
        $key = "$($spec.Namespace)/$($spec.Name)"

        $ready[$key] = New-ProbePod `
            -Namespace $spec.Namespace `
            -Name $spec.Name `
            -Labels $spec.Labels
    }

    # ------------------------------------------------------------
    # 4. DNS tests
    # ------------------------------------------------------------

    Write-Host "`n========== DNS TESTS =========="

    if ($ready["platform/np-test-api"]) {
        Test-Dns `
            "DNS: platform API probe -> platform-api" `
            "platform" "np-test-api" `
            "platform-api.platform.svc.cluster.local"

        Test-Dns `
            "DNS: platform API probe -> postgres" `
            "platform" "np-test-api" `
            "postgres.platform.svc.cluster.local"
    }
    else {
        Add-Result "DNS: platform API probe -> platform-api" `
            "resolve" "skipped" "INCONCLUSIVE" "API probe unavailable."

        Add-Result "DNS: platform API probe -> postgres" `
            "resolve" "skipped" "INCONCLUSIVE" "API probe unavailable."
    }

    if ($ready["secrets/np-test-secrets"]) {
        Test-Dns `
            "DNS: secrets probe -> openbao" `
            "secrets" "np-test-secrets" `
            "openbao.secrets.svc.cluster.local"
    }
    else {
        Add-Result "DNS: secrets probe -> openbao" `
            "resolve" "skipped" "INCONCLUSIVE" "Secrets probe unavailable."
    }

    # ------------------------------------------------------------
    # 5. Allowed traffic
    # ------------------------------------------------------------

    Write-Host "`n========== ALLOWED TRAFFIC =========="

    $allowedTests = @(
        @{
            Name = "Allow: gateway -> API"
            Namespace = "platform"
            Pod = "np-test-gateway"
            Key = "platform/np-test-gateway"
            Host = "platform-api.platform.svc.cluster.local"
            Port = 8000
        },
        @{
            Name = "Allow: API -> PostgreSQL"
            Namespace = "platform"
            Pod = "np-test-api"
            Key = "platform/np-test-api"
            Host = "postgres.platform.svc.cluster.local"
            Port = 5432
        },
        @{
            Name = "Allow: API -> Redis"
            Namespace = "platform"
            Pod = "np-test-api"
            Key = "platform/np-test-api"
            Host = "redis.platform.svc.cluster.local"
            Port = 6379
        },
        @{
            Name = "Allow: API -> OpenBao"
            Namespace = "platform"
            Pod = "np-test-api"
            Key = "platform/np-test-api"
            Host = "openbao.secrets.svc.cluster.local"
            Port = 8200
        }
    )

    foreach ($test in $allowedTests) {
        if ($ready[$test.Key]) {
            Test-Tcp `
                $test.Name `
                $test.Namespace `
                $test.Pod `
                $test.Host `
                $test.Port `
                "allow"
        }
        else {
            Add-Result $test.Name "allow" "skipped" "INCONCLUSIVE" "Source probe unavailable."
        }
    }

    # ------------------------------------------------------------
    # 6. Denied traffic
    # ------------------------------------------------------------

    Write-Host "`n========== DENIED TRAFFIC =========="

    $deniedTests = @(
        @{
            Name = "Deny: default -> PostgreSQL"
            Namespace = "default"
            Pod = "np-test-default"
            Key = "default/np-test-default"
            Host = "postgres.platform.svc.cluster.local"
            Port = 5432
        },
        @{
            Name = "Deny: default -> Redis"
            Namespace = "default"
            Pod = "np-test-default"
            Key = "default/np-test-default"
            Host = "redis.platform.svc.cluster.local"
            Port = 6379
        },
        @{
            Name = "Deny: default -> OpenBao"
            Namespace = "default"
            Pod = "np-test-default"
            Key = "default/np-test-default"
            Host = "openbao.secrets.svc.cluster.local"
            Port = 8200
        },
        @{
            Name = "Deny: default -> API"
            Namespace = "default"
            Pod = "np-test-default"
            Key = "default/np-test-default"
            Host = "platform-api.platform.svc.cluster.local"
            Port = 8000
        },
        @{
            Name = "Deny: secrets -> PostgreSQL"
            Namespace = "secrets"
            Pod = "np-test-secrets"
            Key = "secrets/np-test-secrets"
            Host = "postgres.platform.svc.cluster.local"
            Port = 5432
        }
    )

    foreach ($test in $deniedTests) {
        if ($ready[$test.Key]) {
            Test-Tcp `
                $test.Name `
                $test.Namespace `
                $test.Pod `
                $test.Host `
                $test.Port `
                "deny"
        }
        else {
            Add-Result $test.Name "deny" "skipped" "INCONCLUSIVE" "Source probe unavailable."
        }
    }
}
finally {
    # ------------------------------------------------------------
    # 7. Cleanup
    # ------------------------------------------------------------

    Write-Host "`n========== TEST POD CLEANUP =========="

    Remove-ProbePod "platform" "np-test-gateway"
    Remove-ProbePod "platform" "np-test-api"
    Remove-ProbePod "default" "np-test-default"
    Remove-ProbePod "secrets" "np-test-secrets"
}

# ------------------------------------------------------------
# 8. Evidence and final result
# ------------------------------------------------------------

Write-Host "`n========== FINAL RESULTS =========="

$script:Results |
    Format-Table Test, Expected, Actual, Result -AutoSize |
    Out-String |
    Write-Host

$pass = @($script:Results | Where-Object Result -eq "PASS").Count
$fail = @($script:Results | Where-Object Result -eq "FAIL").Count
$other = @(
    $script:Results |
        Where-Object { $_.Result -in @("ERROR", "INCONCLUSIVE") }
).Count

if (-not (Test-Path $EvidenceDir)) {
    New-Item -ItemType Directory -Path $EvidenceDir -Force | Out-Null
}

$evidence = Join-Path $EvidenceDir "network-policy-tests.md"

$lines = @(
    "# Network Policy Verification",
    "",
    "Run: $RunStamp",
    "Probe image: $ProbeImage",
    "",
    "Summary: $pass PASS, $fail FAIL, $other INCONCLUSIVE/ERROR",
    "",
    "| Test | Expected | Actual | Result | Detail |",
    "|------|----------|--------|--------|--------|"
)

foreach ($result in $script:Results) {
    $lines += "| $($result.Test) | $($result.Expected) | $($result.Actual) | $($result.Result) | $($result.Detail) |"
}

$lines | Set-Content -LiteralPath $evidence -Encoding UTF8

Write-Host "`nEvidence written: $evidence"

if ($fail -gt 0) {
    Write-Host "RESULT: FAIL ($fail failing)"
    exit 1
}

if ($other -gt 0) {
    Write-Host "RESULT: INCOMPLETE ($other inconclusive or errored)"
    exit 2
}

Write-Host "RESULT: ALL PASS"
exit 0
