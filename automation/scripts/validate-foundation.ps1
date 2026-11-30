[CmdletBinding()]
param(
    [string]$Endpoint = "http://localhost:4566"
)

$ErrorActionPreference = "Stop"
$terraformDir = Join-Path $PSScriptRoot "..\..\infrastructure\terraform"
$terraformDir = [System.IO.Path]::GetFullPath($terraformDir)

Write-Host "Checking LocalStack health..."
$health = Invoke-RestMethod -Uri "$($Endpoint.TrimEnd('/'))/_localstack/health" -TimeoutSec 10
if ($null -eq $health) {
    throw "LocalStack returned an empty health response."
}

Write-Host "Checking Terraform outputs..."
$outputJson = & terraform "-chdir=$terraformDir" output -json
if ($LASTEXITCODE -ne 0) {
    throw "Terraform output failed. Run terraform apply first."
}
$outputs = $outputJson | ConvertFrom-Json
$required = @("s3_bucket_name", "sqs_queue_url", "dynamodb_table_name")
foreach ($name in $required) {
    if ($null -eq $outputs.$name -or [string]::IsNullOrWhiteSpace([string]$outputs.$name.value)) {
        throw "Required Terraform output '$name' is missing."
    }
    Write-Host ("OK: {0} = {1}" -f $name, $outputs.$name.value)
}

Write-Host "Foundation validation passed."
