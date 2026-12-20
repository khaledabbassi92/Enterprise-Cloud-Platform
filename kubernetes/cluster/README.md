# Kubernetes Cluster Foundation

## Overview

Local Kubernetes infrastructure for the Enterprise Cloud Platform.

## Cluster

- Distribution: kind
- Nodes: 1 control-plane, 2 workers
- Cluster name: `enterprise-platform`
- Host ports: HTTP redirect `8080`, HTTPS `8443`

## Namespaces

| Namespace | Purpose |
|---|---|
| `platform` | API, gateway, PostgreSQL and Redis |
| `secrets` | OpenBao |
| `monitoring` | Later observability milestone |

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
