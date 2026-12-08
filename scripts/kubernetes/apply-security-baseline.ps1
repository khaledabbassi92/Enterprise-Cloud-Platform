# --------------------------------------------------
# 7. Platform API
# --------------------------------------------------

Write-Host '[7/9] Building and deploying platform API...' -ForegroundColor Cyan

if (-not $SkipBuild) {
    $dockerBuildArguments = @(
        'build',
        '--progress=plain'
    )

    # On Linux, use the host network for build-time package downloads.
    # This avoids Docker bridge DNS/routing issues on local Docker Engine.
    if ($IsLinux) {
        $dockerBuildArguments += @('--network=host')
    }

    $dockerBuildArguments += @(
        '-t', 'platform-api:local',
        '-f', './platform/api/Dockerfile',
        './platform/api'
    )

    & docker @dockerBuildArguments

    if ($LASTEXITCODE -ne 0) {
        throw 'API image build failed. Check the pip/Docker output above; dependency installation now uses a 15-second timeout and one retry.'
    }

    & kind load docker-image platform-api:local --name $ClusterName

    if ($LASTEXITCODE -ne 0) {
        throw 'Loading API image into kind failed.'
    }
}

Invoke-KubectlChecked apply -f ./platform/api/api-deployment.yaml

Invoke-KubectlChecked rollout status deployment/platform-api `
    -n platform --timeout=180s
