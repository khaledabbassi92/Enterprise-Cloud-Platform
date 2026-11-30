[CmdletBinding()]
param(
    [string]$Endpoint = "http://localhost:4566",
    [int]$TimeoutSeconds = 120
)

$ErrorActionPreference = "Stop"
$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
$healthUrl = "$($Endpoint.TrimEnd('/'))/_localstack/health"

Write-Host "Waiting for LocalStack at $healthUrl ..."
while ((Get-Date) -lt $deadline) {
    try {
        $response = Invoke-RestMethod -Uri $healthUrl -Method Get -TimeoutSec 5
        if ($null -ne $response) {
            Write-Host "LocalStack is responding."
            $response | ConvertTo-Json -Depth 8
            exit 0
        }
    }
    catch {
        Start-Sleep -Seconds 3
    }
    Start-Sleep -Seconds 1
}

throw "LocalStack did not become ready within $TimeoutSeconds seconds."
