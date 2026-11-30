
# Kubernetes Cluster Foundation

## Overview

Local Kubernetes infrastructure for the Enterprise Cloud Platform.

## Cluster

- Distribution: kind
- Nodes: 1 control-plane, 2 workers
- Cluster name: enterprise-platform

## Namespaces

| Namespace | Purpose |
|---|---|
| platform | Application and platform services |
| security | Identity and secrets management |
| monitoring | Metrics and observability |

## Create cluster

```powershell
kind create cluster --config kubernetes/cluster/kind-config.yaml
```

## Apply namespaces

```powershell
kubectl apply -f kubernetes/cluster/namespace.yaml
```

## Verify

```powershell
kubectl get nodes -o wide
kubectl get namespaces
kubectl cluster-info
```
