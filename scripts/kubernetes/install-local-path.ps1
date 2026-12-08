[CmdletBinding()]
param(
    [string]$ProvisionerVersion = 'v0.0.30'
)

$ErrorActionPreference = 'Stop'
$manifestUrl = "https://raw.githubusercontent.com/rancher/local-path-provisioner/$ProvisionerVersion/deploy/local-path-storage.yaml"

Write-Host "`n=== LOCAL PATH STORAGE CONFIGURATION ===" -ForegroundColor Cyan

# Install (or upgrade to) the pinned provisioner. Requires a Ready node (CNI up).
kubectl apply -f $manifestUrl
if ($LASTEXITCODE -ne 0) { throw 'Could not apply the local-path provisioner manifest.' }

kubectl rollout status deployment/local-path-provisioner -n local-path-storage --timeout=180s
if ($LASTEXITCODE -ne 0) { throw 'Local-path provisioner rollout failed.' }

kubectl get storageclass local-path | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'StorageClass local-path does not exist.' }

# Make local-path the only default StorageClass. Out-String is required so
# ConvertFrom-Json receives one JSON document on Windows PowerShell 5.1.
$classesJson = (kubectl get storageclass -o json | Out-String)
if ($LASTEXITCODE -ne 0) { throw 'Could not list StorageClasses.' }
$classes = $classesJson | ConvertFrom-Json

foreach ($sc in $classes.items) {
    $name = $sc.metadata.name
    $annotations = $sc.metadata.annotations
    $defaultAnnotation = $null

    # Kubernetes omits the annotations object/key when no annotations exist.
    # Access it through PSObject.Properties to avoid strict-mode missing-member errors.
    if ($null -ne $annotations) {
        $annotationProperty = $annotations.PSObject.Properties['storageclass.kubernetes.io/is-default-class']
        if ($null -ne $annotationProperty) {
            $defaultAnnotation = $annotationProperty.Value
        }
    }

    if ($name -ne 'local-path' -and $defaultAnnotation -eq 'true') {
        Write-Host "Removing default from $name"
        kubectl annotate storageclass $name storageclass.kubernetes.io/is-default-class=false --overwrite
        if ($LASTEXITCODE -ne 0) { throw "Failed updating StorageClass $name" }
    }
}

kubectl annotate storageclass local-path storageclass.kubernetes.io/is-default-class=true --overwrite
if ($LASTEXITCODE -ne 0) { throw 'Failed setting local-path as default.' }

Write-Host "`n=== STORAGE CLASS VERIFICATION ===" -ForegroundColor Green
kubectl get storageclass
if ($LASTEXITCODE -ne 0) { throw 'StorageClass verification failed.' }

Write-Host "`nLocal-path storage configuration completed." -ForegroundColor Green
