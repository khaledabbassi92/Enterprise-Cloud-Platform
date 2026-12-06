# Installs Calico (a NetworkPolicy-enforcing CNI) into the kind cluster.
# Requires a cluster created from kubernetes/config/kind-config.yaml
# (disableDefaultCNI: true). The script refuses to install over an existing kindnet CNI.
param(
    [string]$ClusterName = 'enterprise-platform',
    [string]$CalicoVersion = 'v3.33.0'
)

$ErrorActionPreference = "Stop"

$context = kubectl config current-context
if ($context -ne "kind-$ClusterName") {
    throw "Current kubectl context is '$context'. Switch with: kubectl config use-context kind-$ClusterName"
}

$kindnet = kubectl get daemonset kindnet -n kube-system --ignore-not-found -o name
if ($kindnet) {
    throw "kindnet is installed. This security profile requires kindnet to be disabled at cluster creation. Recreate the cluster with kubernetes/config/kind-config.yaml before installing Calico."
}

$existing = kubectl get daemonset calico-node -n kube-system --ignore-not-found -o name
if ($existing) {
    Write-Host "Calico is already installed."
} else {
    $url = "https://raw.githubusercontent.com/projectcalico/calico/$CalicoVersion/manifests/calico.yaml"
    Write-Host "Installing Calico $CalicoVersion from $url ..."
    kubectl apply -f $url
    if ($LASTEXITCODE -ne 0) { throw "Calico manifest apply failed." }
}

kubectl rollout status daemonset/calico-node -n kube-system --timeout=300s
if ($LASTEXITCODE -ne 0) { throw "calico-node did not become ready." }

kubectl rollout status deployment/calico-kube-controllers -n kube-system --timeout=300s
if ($LASTEXITCODE -ne 0) { throw "calico-kube-controllers did not become ready." }

kubectl wait --for=condition=Ready nodes --all --timeout=300s
if ($LASTEXITCODE -ne 0) { throw "Nodes did not become Ready after the CNI install." }

Write-Host "Calico is running. NetworkPolicy enforcement is now active in this cluster."
kubectl get pods -n kube-system -l k8s-app=calico-node -o wide
