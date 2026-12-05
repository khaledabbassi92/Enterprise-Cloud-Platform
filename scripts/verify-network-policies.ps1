
$ErrorActionPreference = 'Stop'

# Prevent native kubectl stderr from terminating the script in PowerShell 7.
if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) {
    $PSNativeCommandUseErrorActionPreference = $false
}

$root = Split-Path $PSScriptRoot -Parent
$evidenceDir = Join-Path $root 'evidence\security'
$evidenceFile = Join-Path $evidenceDir 'network-policy-tests.md'

New-Item -ItemType Directory -Force -Path $evidenceDir | Out-Null

$rows = [System.Collections.Generic.List[object]]::new()

function Add-Result {
    param(
        [string]$Name,
        [string]$Expected,
        [bool]$Actual
    )

    $actualText = if ($Actual) { 'connected' } else { 'blocked' }
    $passed = (($Expected -eq 'allow') -eq $Actual)
    $result = if ($passed) { 'PASS' } else { 'FAIL' }

    $row = [pscustomobject]@{
        Test     = $Name
        Expected = $Expected
        Actual   = $actualText
        Result   = $result
    }

    $rows.Add($row)

    $color = if ($passed) { 'Green' } else { 'Red' }

    Write-Host ("[{0}] {1} | Expected: {2} | Actual: {3}" -f `
        $result, $Name, $Expected, $actualText) -ForegroundColor $color
}

function Invoke-Kubectl {
    param([string[]]$Arguments)

    $output = @(& kubectl @Arguments 2>&1)
    $exitCode = $LASTEXITCODE

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = ($output -join "`n")
    }
}

function Get-Pod {
    param(
        [string]$Namespace,
        [string]$Label
    )

    $result = Invoke-Kubectl @(
        'get', 'pods',
        '-n', $Namespace,
        '-l', $Label,
        '-o', 'jsonpath={.items[0].metadata.name}'
    )

    if ($result.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($result.Output)) {
        throw "Could not find pod: $Namespace / $Label. $($result.Output)"
    }

    return $result.Output.Trim()
}


function Test-Tcp {
    param(
        [string]$Namespace,
        [string]$Pod,
        [string]$HostName,
        [int]$Port
    )

    Write-Host "  Checking $Namespace/$Pod -> ${HostName}:$Port"

    # First attempt: netcat.
    $result = Invoke-Kubectl @(
        'exec', '-n', $Namespace, $Pod, '--',
        'nc', '-z', '-w', '4', $HostName, "$Port"
    )

    if ($result.ExitCode -eq 0) {
        Write-Host '  Probe: nc succeeded.' -ForegroundColor DarkGreen
        return $true
    }

    # Fall back to Python for images without netcat.
    $pythonProbe = "import socket,sys; s=socket.socket(); s.settimeout(4); result=s.connect_ex((sys.argv[1],int(sys.argv[2]))); s.close(); sys.exit(0 if result==0 else 1)"

    foreach ($pythonCommand in @('python3', 'python')) {
        $result = Invoke-Kubectl @(
            'exec', '-n', $Namespace, $Pod, '--',
            $pythonCommand, '-c', $pythonProbe, $HostName, "$Port"
        )

        if ($result.ExitCode -eq 0) {
            Write-Host "  Probe: $pythonCommand succeeded." -ForegroundColor DarkGreen
            return $true
        }

        if ($result.Output -match 'executable file not found') {
            continue
        }

        # Python exists and ran: nonzero means connection failed.
        if ($result.Output -notmatch 'executable file not found') {
            Write-Host "  Connection probe failed: $($result.Output)" -ForegroundColor DarkYellow
            return $false
        }
    }

    Write-Host '  ERROR: Neither nc nor Python is available.' -ForegroundColor Red
    throw "No TCP probing utility available in $Namespace/$Pod"
}


function Test-Dns {
    param(
        [string]$Namespace,
        [string]$Pod,
        [string]$Hostname
    )

    Write-Host "  Resolving $Hostname from $Namespace/$Pod"

    # Official BusyBox image exposes nslookup as a direct applet.
    $result = Invoke-Kubectl @(
        'exec',
        '-n', $Namespace,
        $Pod,
        '--',
        'nslookup', $Hostname
    )

    if ($result.ExitCode -eq 0) {
        Write-Host $result.Output
        return $true
    }

    Write-Host "  DNS diagnostic: $($result.Output)" -ForegroundColor DarkYellow
    return $false
}

function Write-Section {
    param([string]$Name)

    Write-Host "`n========== $Name ==========" -ForegroundColor Cyan
}

function Write-Evidence {
    $failed = @($rows | Where-Object { $_.Result -eq 'FAIL' })

    $summary = if ($failed.Count -eq 0) {
        "All $($rows.Count) tests passed."
    }
    else {
        "$($failed.Count) of $($rows.Count) tests failed."
    }

    $md = @(
        '# NetworkPolicy enforcement tests'
        ''
        "- Run: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')"
        '- CNI: Calico'
        "- Result: $summary"
        ''
        '| Test | Expected | Actual | Result |'
        '|---|---|---|---|'
    )

    foreach ($r in $rows) {
        $md += "| $($r.Test) | $($r.Expected) | $($r.Actual) | $($r.Result) |"
    }

    Set-Content -Path $evidenceFile -Value $md -Encoding UTF8

    return [pscustomobject]@{
        Failed = $failed
        Summary = $summary
    }
}

$testPods = @(
    @{ Name = 'np-test-platform'; NS = 'platform' },
    @{ Name = 'np-test-default'; NS = 'default' },
    @{ Name = 'np-test-secrets'; NS = 'secrets' }
)

$runFailed = $false

try {
    Write-Section 'CALICO STATUS'

    $calicoResult = Invoke-Kubectl @(
        'get', 'daemonset', 'calico-node',
        '-n', 'kube-system',
        '-o', 'json'
    )

    if ($calicoResult.ExitCode -ne 0) {
        throw "Unable to retrieve Calico status: $($calicoResult.Output)"
    }

    $calico = $calicoResult.Output | ConvertFrom-Json

    Write-Host "Desired: $($calico.status.desiredNumberScheduled)"
    Write-Host "Ready:   $($calico.status.numberReady)"

    if ($calico.status.numberReady -ne $calico.status.desiredNumberScheduled) {
        throw 'Calico is not Ready on every node.'
    }

    Write-Host 'Calico is ready.' -ForegroundColor Green

    Write-Section 'REQUIRED POLICIES'

    $required = @(
        'platform/platform-default-deny',
        'platform/platform-allow-dns',
        'platform/gateway-ingress',
        'platform/gateway-to-api',
        'platform/api-from-gateway',
        'platform/api-to-data-services',
        'platform/postgres-from-api',
        'platform/redis-from-api',
        'secrets/secrets-default-deny',
        'secrets/secrets-allow-dns',
        'secrets/openbao-from-api'
    )

    $policyResult = Invoke-Kubectl @(
        'get', 'networkpolicy', '-A', '-o', 'json'
    )

    if ($policyResult.ExitCode -ne 0) {
        throw "Unable to retrieve NetworkPolicies: $($policyResult.Output)"
    }

    $all = $policyResult.Output | ConvertFrom-Json

    $present = @(
        $all.items | ForEach-Object {
            "$($_.metadata.namespace)/$($_.metadata.name)"
        }
    )

    foreach ($policy in $required) {
        if ($policy -in $present) {
            Write-Host "[FOUND]   $policy" -ForegroundColor Green
        }
        else {
            Write-Host "[MISSING] $policy" -ForegroundColor Red
        }
    }

    $missing = @($required | Where-Object { $_ -notin $present })

    if ($missing.Count -gt 0) {
        throw "Missing policies: $($missing -join ', ')"
    }

    Write-Host 'All required policies exist.' -ForegroundColor Green

    Write-Section 'WORKLOAD READINESS'

    $workloads = @(
        @{ Type = 'deployment'; Name = 'platform-api'; NS = 'platform' },
        @{ Type = 'deployment'; Name = 'platform-gateway'; NS = 'platform' },
        @{ Type = 'statefulset'; Name = 'postgres'; NS = 'platform' },
        @{ Type = 'deployment'; Name = 'redis'; NS = 'platform' },
        @{ Type = 'statefulset'; Name = 'openbao'; NS = 'secrets' }
    )

    foreach ($w in $workloads) {
        Write-Host "Checking $($w.Type)/$($w.Name) in $($w.NS)..."

        $result = Invoke-Kubectl @(
            'rollout', 'status',
            "$($w.Type)/$($w.Name)",
            '-n', $w.NS,
            '--timeout=60s'
        )

        if ($result.Output) {
            Write-Host $result.Output
        }

        if ($result.ExitCode -ne 0) {
            throw "$($w.Name) is not Ready."
        }

        Write-Host "[READY] $($w.Name)" -ForegroundColor Green
    }

    Write-Section 'TEST PODS'

    foreach ($p in $testPods) {
        Write-Host "Preparing $($p.NS)/$($p.Name)..."

        $delete = Invoke-Kubectl @(
            'delete', 'pod', $p.Name,
            '-n', $p.NS,
            '--ignore-not-found'
        )

        if ($delete.ExitCode -ne 0) {
            throw "Could not remove existing test pod $($p.Name): $($delete.Output)"
        }

        $manifest = @{
            apiVersion = 'v1'
            kind = 'Pod'
            metadata = @{
                name = $p.Name
                namespace = $p.NS
            }
            spec = @{
                restartPolicy = 'Never'
                securityContext = @{
                    runAsNonRoot = $true
                    runAsUser = 10001
                    runAsGroup = 10001
                    seccompProfile = @{
                        type = 'RuntimeDefault'
                    }
                }
                containers = @(
                    @{
                        name = $p.Name
                        image = 'busybox:1.36.1'
                        imagePullPolicy = 'IfNotPresent'
                        command = @('sh', '-c')
                        args = @('sleep 3600')
                        securityContext = @{
                            allowPrivilegeEscalation = $false
                            capabilities = @{
                                drop = @('ALL')
                            }
                        }
                    }
                )
            }
        }

        $manifestPath = Join-Path $env:TEMP "$($p.Name)-manifest.json"
        $manifestJson = $manifest | ConvertTo-Json -Depth 12 -Compress

        try {
            [System.IO.File]::WriteAllText(
                $manifestPath,
                $manifestJson,
                [System.Text.UTF8Encoding]::new($false)
            )

            $apply = Invoke-Kubectl @('apply', '-f', $manifestPath)

            if ($apply.Output) {
                Write-Host $apply.Output
            }

            if ($apply.ExitCode -ne 0) {
                throw "Failed creating $($p.Name): $($apply.Output)"
            }
        }
        finally {
            Remove-Item $manifestPath -Force -ErrorAction SilentlyContinue
        }
    }

    foreach ($p in $testPods) {
        Write-Host "Waiting for $($p.NS)/$($p.Name)..."

        $wait = Invoke-Kubectl @(
            'wait',
            '--for=condition=Ready',
            "pod/$($p.Name)",
            '-n', $p.NS,
            '--timeout=180s'
        )

        if ($wait.Output) {
            Write-Host $wait.Output
        }

        if ($wait.ExitCode -ne 0) {
            throw "Test pod $($p.Name) did not become Ready: $($wait.Output)"
        }

        Write-Host "[READY] $($p.Name)" -ForegroundColor Green
    }

    $api = Get-Pod 'platform' 'app=platform-api'
    $gateway = Get-Pod 'platform' 'app=platform-gateway'

    Write-Host "`nAPI pod:     $api"
    Write-Host "Gateway pod: $gateway"

    Write-Section 'DNS TESTS'

    Add-Result 'Platform test pod -> API DNS' 'allow' `
        (Test-Dns 'platform' 'np-test-platform' 'platform-api.platform.svc.cluster.local')

    Add-Result 'Platform test pod -> PostgreSQL DNS' 'allow' `
        (Test-Dns 'platform' 'np-test-platform' 'postgres.platform.svc.cluster.local')

    Add-Result 'Secrets test pod -> OpenBao DNS' 'allow' `
        (Test-Dns 'secrets' 'np-test-secrets' 'openbao.secrets.svc.cluster.local')

    Write-Section 'ALLOWED TRAFFIC'

    Add-Result 'Gateway -> API' 'allow' `
        (Test-Tcp 'platform' $gateway 'platform-api.platform.svc.cluster.local' 8000)

    Add-Result 'API -> PostgreSQL' 'allow' `
        (Test-Tcp 'platform' $api 'postgres.platform.svc.cluster.local' 5432)

    Add-Result 'API -> Redis' 'allow' `
        (Test-Tcp 'platform' $api 'redis.platform.svc.cluster.local' 6379)

    Add-Result 'API -> OpenBao' 'allow' `
        (Test-Tcp 'platform' $api 'openbao.secrets.svc.cluster.local' 8200)

    Write-Section 'DENIED TRAFFIC'

    Add-Result 'Untrusted platform -> API' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'platform-api.platform.svc.cluster.local' 8000)

    Add-Result 'Untrusted platform -> PostgreSQL' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'postgres.platform.svc.cluster.local' 5432)

    Add-Result 'Untrusted platform -> Redis' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'redis.platform.svc.cluster.local' 6379)

    Add-Result 'Untrusted platform -> OpenBao' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'openbao.secrets.svc.cluster.local' 8200)

    Add-Result 'Default namespace -> API' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'platform-api.platform.svc.cluster.local' 8000)

    Add-Result 'Default namespace -> PostgreSQL' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'postgres.platform.svc.cluster.local' 5432)

    Add-Result 'Default namespace -> Redis' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'redis.platform.svc.cluster.local' 6379)

    Add-Result 'Default namespace -> OpenBao' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'openbao.secrets.svc.cluster.local' 8200)
}
catch {
    $runFailed = $true
    Write-Host "`nSCRIPT ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    Write-Section 'TEST POD CLEANUP'

    foreach ($p in $testPods) {
        $delete = Invoke-Kubectl @(
            'delete', 'pod', $p.Name,
            '-n', $p.NS,
            '--ignore-not-found',
            '--wait=false'
        )

        if ($delete.ExitCode -eq 0) {
            Write-Host "[CLEANED] $($p.NS)/$($p.Name)" -ForegroundColor Green
        }
        else {
            Write-Host "[CLEANUP ERROR] $($p.NS)/$($p.Name): $($delete.Output)" -ForegroundColor Red
            $runFailed = $true
        }
    }
}

Write-Section 'FINAL RESULTS'

if ($rows.Count -gt 0) {
    $rows | Format-Table -AutoSize
}
else {
    Write-Host 'No network tests were executed.' -ForegroundColor Yellow
}


$report = Write-Evidence

$hasFailures = $report.Failed.Count -gt 0
$hasErrors = $runFailed

if ($hasErrors) {
    $finalSummary = "INCOMPLETE: Script encountered an execution error."
}
elseif ($hasFailures) {
    $finalSummary = "FAILED: $($report.Failed.Count) test(s) failed."
}
else {
    $finalSummary = "PASSED: All $($rows.Count) network tests passed."
}

Write-Host "`n$finalSummary" -ForegroundColor $(
    if ($hasErrors -or $hasFailures) { 'Red' } else { 'Green' }
)

Write-Host "Evidence file: $evidenceFile"

if ($hasFailures -or $hasErrors) {
    exit 1
}

exit 0

