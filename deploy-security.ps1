$ErrorActionPreference = 'Stop'
$root = Split-Path $MyInvocation.MyCommand.Path -Parent
Set-Location $root
& .\scripts\apply-security-baseline.ps1 @args
if ($LASTEXITCODE -ne 0) { throw 'Security deployment failed.' }
