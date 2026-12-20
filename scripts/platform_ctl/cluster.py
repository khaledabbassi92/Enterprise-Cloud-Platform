"""Kind cluster lifecycle, Calico CNI guard/install, and local-path storage setup."""
from __future__ import annotations

import json
import logging

from .config import PlatformConfig
from .runner import PlatformError, kubectl, retry_until, run_command

logger = logging.getLogger("platform_ctl.cluster")


def list_kind_node_containers(cluster_name: str) -> list[str]:
    res = run_command(
        [
            "docker", "ps", "-a",
            "--filter", f"label=io.x-k8s.kind.cluster={cluster_name}",
            "--format", "{{.Names}}",
        ],
        check=True,
        description="list kind node containers",
    )
    return [line.strip() for line in res.stdout.splitlines() if line.strip()]


def resume_existing_nodes(cfg: PlatformConfig) -> bool:
    """Start stopped Kind node containers and wait for the Kubernetes API."""
    nodes = list_kind_node_containers(cfg.cluster_name)
    if not nodes:
        return False

    for node in nodes:
        state = run_command(
            ["docker", "inspect", "--format", "{{.State.Running}}", node],
            description=f"inspect node {node}",
        ).stdout.strip()
        if state == "false":
            logger.info("Starting stopped Kind node container: %s", node)
            run_command(["docker", "start", node], description=f"start node {node}")

    logger.info("Waiting for Kubernetes API on context %s...", cfg.context)
    retry_until(
        lambda: kubectl("cluster-info", context=cfg.context, check=False).returncode == 0,
        attempts=60,
        delay_seconds=2.0,
        description="Kubernetes API recovery",
    )
    return True


def ensure_kind_cluster(cfg: PlatformConfig) -> None:
    """Create the Kind cluster from kubernetes/config/kind-config.yaml if missing."""
    res = run_command(["kind", "get", "clusters"], check=False, description="list kind clusters")
    lines = [line.strip() for line in (res.stdout + "\n" + res.stderr).splitlines() if line.strip()]
    existing = [line for line in lines if line != "No kind clusters found."]
    if res.returncode != 0 and "No kind clusters found." not in lines:
        raise PlatformError(f"Failed to list kind clusters: {' '.join(lines)}")

    if cfg.cluster_name in existing:
        logger.info("Kind cluster '%s' already exists.", cfg.cluster_name)
    else:
        if not cfg.kind_config_file.is_file():
            raise PlatformError(f"Kind config file not found: {cfg.kind_config_file}")
        logger.info("Creating Kind cluster '%s'...", cfg.cluster_name)
        run_command(
            [
                "kind", "create", "cluster",
                "--name", cfg.cluster_name,
                "--config", str(cfg.kind_config_file),
                "--wait", "5m",
            ],
            capture=False,
            description="create kind cluster",
        )

    kubectl("config", "use-context", cfg.context)
    kubectl("cluster-info", context=cfg.context)


def verify_kind_config_disables_default_cni(cfg: PlatformConfig) -> None:
    if not cfg.kind_config_file.is_file():
        raise PlatformError(f"Kind configuration not found: {cfg.kind_config_file}")
    content = cfg.kind_config_file.read_text(encoding="utf-8")
    if "disableDefaultCNI: true" not in content:
        raise PlatformError(
            "Kind configuration must set 'disableDefaultCNI: true' so Calico enforces NetworkPolicies."
        )


def install_calico(cfg: PlatformConfig) -> None:
    """Install pinned Calico CNI, refusing to layer over kindnet."""
    current_context = kubectl("config", "current-context").stdout.strip()
    if current_context != cfg.context:
        kubectl("config", "use-context", cfg.context)

    kindnet = kubectl(
        "get", "daemonset", "kindnet", "-n", "kube-system", "--ignore-not-found", "-o", "name",
        context=cfg.context,
    ).stdout.strip()
    if kindnet:
        raise PlatformError(
            "kindnet is installed. Recreate the cluster with kubernetes/config/kind-config.yaml "
            "before installing Calico."
        )

    existing = kubectl(
        "get", "daemonset", "calico-node", "-n", "kube-system", "--ignore-not-found", "-o", "name",
        context=cfg.context,
    ).stdout.strip()
    if existing:
        logger.info("Calico is already installed.")
    else:
        url = f"https://raw.githubusercontent.com/projectcalico/calico/{cfg.calico_version}/manifests/calico.yaml"
        logger.info("Installing Calico %s...", cfg.calico_version)
        kubectl("apply", "-f", url, context=cfg.context, capture=False)

    kubectl("rollout", "status", "daemonset/calico-node", "-n", "kube-system", "--timeout=300s", context=cfg.context, capture=False)
    kubectl("rollout", "status", "deployment/calico-kube-controllers", "-n", "kube-system", "--timeout=300s", context=cfg.context, capture=False)
    kubectl("wait", "--for=condition=Ready", "nodes", "--all", "--timeout=300s", context=cfg.context, capture=False)


def install_local_path_storage(cfg: PlatformConfig) -> None:
    """Install pinned local-path-provisioner and ensure it is the only default StorageClass."""
    url = (
        f"https://raw.githubusercontent.com/rancher/local-path-provisioner/"
        f"{cfg.local_path_version}/deploy/local-path-storage.yaml"
    )
    logger.info("Configuring local-path storage (%s)...", cfg.local_path_version)
    kubectl("apply", "-f", url, context=cfg.context, capture=False)
    kubectl(
        "rollout", "status", "deployment/local-path-provisioner",
        "-n", "local-path-storage", "--timeout=180s",
        context=cfg.context, capture=False,
    )

    classes = json.loads(kubectl("get", "storageclass", "-o", "json", context=cfg.context).stdout)
    for item in classes.get("items", []):
        name = item["metadata"]["name"]
        annotations = item["metadata"].get("annotations") or {}
        is_default = annotations.get("storageclass.kubernetes.io/is-default-class") == "true"
        if name != "local-path" and is_default:
            logger.info("Removing default annotation from StorageClass %s", name)
            kubectl(
                "annotate", "storageclass", name,
                "storageclass.kubernetes.io/is-default-class=false", "--overwrite",
                context=cfg.context,
            )

    kubectl(
        "annotate", "storageclass", "local-path",
        "storageclass.kubernetes.io/is-default-class=true", "--overwrite",
        context=cfg.context,
    )


def stop_cluster_safely(cfg: PlatformConfig) -> None:
    """Scale down workloads, wait for pods to exit, then stop Kind node containers."""
    nodes = list_kind_node_containers(cfg.cluster_name)
    if not nodes:
        logger.info("No Kind node containers found for cluster '%s'.", cfg.cluster_name)
        return

    api_up = kubectl("cluster-info", context=cfg.context, check=False).returncode == 0
    if api_up:
        for namespace in (cfg.platform_namespace, cfg.secrets_namespace):
            ns_exists = kubectl(
                "get", "namespace", namespace, "--ignore-not-found", "-o", "name",
                context=cfg.context,
            ).stdout.strip()
            if not ns_exists:
                continue
            for kind in ("deployment", "statefulset"):
                resources = [
                    r.strip()
                    for r in kubectl(
                        "get", kind, "-n", namespace, "-o", "name",
                        context=cfg.context,
                    ).stdout.splitlines()
                    if r.strip()
                ]
                if resources:
                    kubectl(
                        "scale", kind, "--all", "--replicas=0", "-n", namespace,
                        context=cfg.context, capture=False,
                    )
            pods = [
                p.strip()
                for p in kubectl(
                    "get", "pods", "-n", namespace, "-o", "name",
                    context=cfg.context,
                ).stdout.splitlines()
                if p.strip()
            ]
            if pods:
                kubectl(
                    "wait", "--for=delete", "pod", "--all", "-n", namespace, "--timeout=120s",
                    context=cfg.context, capture=False,
                )
    else:
        logger.warning("Kubernetes API is unavailable; stopping Kind node containers directly.")

    for node in nodes:
        state = run_command(
            ["docker", "inspect", "--format", "{{.State.Running}}", node],
            description=f"inspect node {node}",
        ).stdout.strip()
        if state == "true":
            logger.info("Stopping Kind node container: %s", node)
            run_command(["docker", "stop", node], description=f"stop node {node}")
