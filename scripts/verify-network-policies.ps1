$ErrorActionPreference = 'Stop'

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

    $rows.Add([pscustomobject]@{
        Test = $Name
        Expected = $Expected
        Actual = $actualText
        Result = if ($passed) { 'PASS' } else { 'FAIL' }
    })
}

function Get-Pod {
    param([string]$Namespace, [string]$Label)

    $pod = kubectl get pods -n $Namespace -l $Label `
        -o jsonpath='{.items[0].metadata.name}'

    if ($LASTEXITCODE -ne 0 -or -not $pod) {
        throw "Could not find pod: $Namespace / $Label"
    }

    return $pod.Trim()
}

function Test-Tcp {
    param(
        [string]$Namespace,
        [string]$Pod,
        [string]$HostName,
        [int]$Port
    )

    kubectl exec -n $Namespace $Pod -- nc -z -w 4 $HostName $Port *> $null

    return ($LASTEXITCODE -eq 0)
}

function Test-Dns {
    param(
        [string]$Namespace,
        [string]$Pod,
        [string]$Hostname
    )

    kubectl exec -n $Namespace $Pod -- busybox nslookup $Hostname *> $null

    return ($LASTEXITCODE -eq 0)
}

Write-Host "`n========== CALICO STATUS ==========" -ForegroundColor Cyan

$calico = kubectl get daemonset calico-node -n kube-system -o json |
    ConvertFrom-Json

if ($LASTEXITCODE -ne 0 -or
    $calico.status.numberReady -ne $calico.status.desiredNumberScheduled) {
    throw 'Calico is not Ready on every node.'
}

Write-Host "Calico Ready: $($calico.status.numberReady)" -ForegroundColor Green

Write-Host "`n========== REQUIRED POLICIES ==========" -ForegroundColor Cyan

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

$all = kubectl get networkpolicy -A -o json | ConvertFrom-Json

if ($LASTEXITCODE -ne 0) {
    throw 'Unable to retrieve NetworkPolicies.'
}

$present = @(
    $all.items | ForEach-Object {
        "$($_.metadata.namespace)/$($_.metadata.name)"
    }
)

$missing = @($required | Where-Object { $_ -notin $present })

if ($missing.Count -gt 0) {
    throw "Missing policies: $($missing -join ', ')"
}

Write-Host 'All required policies exist.' -ForegroundColor Green

Write-Host "`n========== WORKLOAD READINESS ==========" -ForegroundColor Cyan

$workloads = @(
    @{ Type = 'deployment'; Name = 'platform-api'; NS = 'platform' },
    @{ Type = 'deployment'; Name = 'platform-gateway'; NS = 'platform' },
    @{ Type = 'statefulset'; Name = 'postgres'; NS = 'platform' },
    @{ Type = 'deployment'; Name = 'redis'; NS = 'platform' },
    @{ Type = 'statefulset'; Name = 'openbao'; NS = 'secrets' }
)

foreach ($w in $workloads) {
    kubectl rollout status "$($w.Type)/$($w.Name)" `
        -n $w.NS --timeout=60s

    if ($LASTEXITCODE -ne 0) {
        throw "$($w.Name) is not Ready."
    }
}

Write-Host "`n========== TEST PODS ==========" -ForegroundColor Cyan

$testPods = @(
    @{ Name = 'np-test-platform'; NS = 'platform' },
    @{ Name = 'np-test-default'; NS = 'default' }
)

try {
    foreach ($p in $testPods) {
        kubectl delete pod $p.Name -n $p.NS `
            --ignore-not-found *> $null

        if ($LASTEXITCODE -ne 0) {
            throw "Could not remove existing test pod $($p.Name)"
        }

        # Use a complete Pod manifest. This avoids kubectl run --overrides,
        # which was rejected as an invalid JSON document by kubectl v1.36.1.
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

        $manifestJson = $manifest | ConvertTo-Json -Depth 12 -Compress
        $manifestPath = Join-Path $env:TEMP "$($p.Name)-manifest.json"

        try {
            [System.IO.File]::WriteAllText(
                $manifestPath,
                $manifestJson,
                [System.Text.UTF8Encoding]::new($false)
            )

            kubectl apply -f $manifestPath
            $applyExitCode = $LASTEXITCODE
        }
        finally {
            Remove-Item $manifestPath -Force -ErrorAction SilentlyContinue
        }

        if ($applyExitCode -ne 0) {
            throw "Failed creating $($p.Name)"
        }
    }

    foreach ($p in $testPods) {
        kubectl wait --for=condition=Ready `
            "pod/$($p.Name)" -n $p.NS --timeout=180s

        if ($LASTEXITCODE -ne 0) {
            throw "Test pod $($p.Name) did not become Ready."
        }
    }

    $api = Get-Pod 'platform' 'app=platform-api'
    $gateway = Get-Pod 'platform' 'app=platform-gateway'
    $postgres = Get-Pod 'platform' 'app=postgres'
    $redis = Get-Pod 'platform' 'app=redis'
    $openbao = Get-Pod 'secrets' 'app=openbao'

    Write-Host "`n========== DNS TESTS ==========" -ForegroundColor Cyan

    Add-Result 'Platform test pod DNS' 'allow' `
        (Test-Dns 'platform' 'np-test-platform' 'platform-api.platform.svc.cluster.local')

    Add-Result 'API DNS' 'allow' `
        (Test-Dns 'platform' $api 'postgres.platform.svc.cluster.local')

    Add-Result 'OpenBao DNS' 'allow' `
        (Test-Dns 'secrets' $openbao 'openbao.secrets.svc.cluster.local')

    Write-Host "`n========== ALLOWED TRAFFIC ==========" -ForegroundColor Cyan

    Add-Result 'Gateway -> API' 'allow' `
        (Test-Tcp 'platform' $gateway 'platform-api.platform.svc.cluster.local' 8000)

    Add-Result 'API -> PostgreSQL' 'allow' `
        (Test-Tcp 'platform' $api 'postgres.platform.svc.cluster.local' 5432)

    Add-Result 'API -> Redis' 'allow' `
        (Test-Tcp 'platform' $api 'redis.platform.svc.cluster.local' 6379)

    Add-Result 'API -> OpenBao' 'allow' `
        (Test-Tcp 'platform' $api 'openbao.secrets.svc.cluster.local' 8200)

    Write-Host "`n========== DENIED TRAFFIC ==========" -ForegroundColor Cyan

    Add-Result 'Untrusted platform -> API' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'platform-api.platform.svc.cluster.local' 8000)

    Add-Result 'Untrusted platform -> PostgreSQL' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'postgres.platform.svc.cluster.local' 5432)

    Add-Result 'Untrusted platform -> Redis' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'redis.platform.svc.cluster.local' 6379)

    Add-Result 'Untrusted platform -> OpenBao' 'deny' `
        (Test-Tcp 'platform' 'np-test-platform' 'openbao.secrets.svc.cluster.local' 8200)

    Add-Result 'Default -> API' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'platform-api.platform.svc.cluster.local' 8000)

    Add-Result 'Default -> PostgreSQL' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'postgres.platform.svc.cluster.local' 5432)

    Add-Result 'Default -> Redis' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'redis.platform.svc.cluster.local' 6379)

    Add-Result 'Default -> OpenBao' 'deny' `
        (Test-Tcp 'default' 'np-test-default' 'openbao.secrets.svc.cluster.local' 8200)

}
finally {
    foreach ($p in $testPods) {
        kubectl delete pod $p.Name -n $p.NS `
            --ignore-not-found *> $null
    }
}

Write-Host "`n========== RESULTS ==========" -ForegroundColor Cyan

$rows | Format-Table -AutoSize

$failed = @($rows | Where-Object { $_.Result -eq 'FAIL' })

$summary = if ($failed.Count -eq 0) {
    "All $($rows.Count) tests passed."
} else {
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

Write-Host "`n$summary" -ForegroundColor $(if ($failed.Count -eq 0) { 'Green' } else { 'Red' })
Write-Host "Evidence: $evidenceFile"

if ($failed.Count -gt 0) {
    throw $summary
}
