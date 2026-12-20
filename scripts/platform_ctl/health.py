"""Cluster rollout checks, PVC readiness, and TLS-verified gateway health probes."""
from __future__ import annotations

import base64
import logging
import ssl
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

from .config import PlatformConfig
from .runner import PlatformError, kubectl, retry_until

logger = logging.getLogger("platform_ctl.health")


def verify_calico_and_storage(cfg: PlatformConfig) -> None:
    kubectl("rollout", "status", "daemonset/calico-node", "-n", "kube-system", "--timeout=300s", context=cfg.context, capture=False)
    kubectl("rollout", "status", "deployment/calico-kube-controllers", "-n", "kube-system", "--timeout=300s", context=cfg.context, capture=False)
    kubectl("rollout", "status", "deployment/local-path-provisioner", "-n", "local-path-storage", "--timeout=180s", context=cfg.context, capture=False)


def verify_pvcs_bound(cfg: PlatformConfig) -> None:
    kubectl(
        "wait", "--for=jsonpath={.status.phase}=Bound",
        f"pvc/postgres-data-{cfg.postgres_name}-0",
        "-n", cfg.platform_namespace, "--timeout=180s",
        context=cfg.context, capture=False,
    )
    kubectl(
        "wait", "--for=jsonpath={.status.phase}=Bound",
        f"pvc/data-{cfg.openbao.pod}",
        "-n", cfg.secrets_namespace, "--timeout=180s",
        context=cfg.context, capture=False,
    )


def verify_workloads_ready(cfg: PlatformConfig) -> None:
    kubectl("wait", "--for=condition=Ready", "nodes", "--all", "--timeout=180s", context=cfg.context, capture=False)
    checks = [
        (f"deployment/{cfg.api_name}", cfg.platform_namespace),
        (f"deployment/{cfg.gateway_name}", cfg.platform_namespace),
        (f"statefulset/{cfg.postgres_name}", cfg.platform_namespace),
        (f"deployment/{cfg.redis_name}", cfg.platform_namespace),
        (f"statefulset/{cfg.openbao.name}", cfg.secrets_namespace),
    ]
    for resource, namespace in checks:
        kubectl("rollout", "status", resource, "-n", namespace, "--timeout=180s", context=cfg.context, capture=False)


def verify_gateway_https(cfg: PlatformConfig) -> None:
    """Probe HTTPS health endpoints trusting the gateway Secret certificate."""
    encoded_cert = kubectl(
        "get", "secret", "platform-gateway-tls",
        "-n", cfg.platform_namespace,
        "-o", "jsonpath={.data.tls\.crt}",
        context=cfg.context,
    ).stdout.strip()
    if not encoded_cert:
        raise PlatformError("platform-gateway-tls Secret does not contain tls.crt")

    cert_bytes = base64.b64decode(encoded_cert)
    with tempfile.TemporaryDirectory(prefix="enterprise-platform-ca-") as tmp:
        ca_path = Path(tmp) / "gateway-ca.crt"
        ca_path.write_bytes(cert_bytes)
        ssl_ctx = ssl.create_default_context(cafile=str(ca_path))

        for endpoint in ("health/live", "health/ready"):
            url = f"https://localhost:{cfg.gateway_https_port}/{endpoint}"

            def _fetch(target_url: str = url) -> str:
                req = urllib.request.Request(target_url, method="GET")
                with urllib.request.urlopen(req, context=ssl_ctx, timeout=10) as resp:
                    if resp.status != 200:
                        raise PlatformError(f"{target_url} returned HTTP {resp.status}")
                    return resp.read().decode("utf-8")

            body = retry_until(
                _fetch,
                predicate=lambda text: bool(text.strip()),
                attempts=20,
                delay_seconds=2.0,
                description=f"HTTPS readiness at {url}",
            )
            logger.info("  [OK] %s -> %s", url, body.strip())


def print_cluster_summary(cfg: PlatformConfig) -> None:
    for title, args in (
        ("NODES", ("get", "nodes", "-o", "wide")),
        ("STORAGE", ("get", "storageclass")),
        ("PVCS", ("get", "pvc", "-A")),
        ("WORKLOADS", ("get", "pods", "-A", "-o", "wide")),
    ):
        logger.info("\n===== %s =====", title)
        kubectl(*args, context=cfg.context, capture=False)
