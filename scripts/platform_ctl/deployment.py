"""Declarative Kubernetes manifest application, image build, and gateway TLS."""
from __future__ import annotations

import logging
import os
import tempfile
from pathlib import Path

from .config import PlatformConfig
from .credentials import k8s_secret_exists
from .runner import kubectl, run_command

logger = logging.getLogger("platform_ctl.deployment")

GATEWAY_OPENSSL_CONF = """[req]
distinguished_name = dn
x509_extensions = v3_req
prompt = no

[dn]
CN = localhost

[v3_req]
subjectAltName = @alt_names
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth

[alt_names]
DNS.1 = localhost
DNS.2 = gateway.local
DNS.3 = platform-gateway
DNS.4 = platform-gateway.platform.svc
DNS.5 = platform-gateway.platform.svc.cluster.local
IP.1 = 127.0.0.1
"""


def apply_declarative_path(cfg: PlatformConfig, relative_path: str) -> None:
    """Apply an existing YAML file or directory without recreating manifests in Python."""
    target = cfg.repo_root / relative_path
    kubectl("apply", "-f", str(target), context=cfg.context, capture=False)


def apply_kustomize(cfg: PlatformConfig, overlay_relative_path: str = "deploy/overlays/local-kind") -> None:
    """Apply a declarative Kustomize overlay."""
    target = cfg.repo_root / overlay_relative_path
    kubectl("apply", "-k", str(target), context=cfg.context, capture=False)


def apply_namespaces_and_rbac(cfg: PlatformConfig) -> None:
    apply_declarative_path(cfg, "security/namespaces.yaml")
    apply_declarative_path(cfg, "security/rbac/platform-api.yaml")


def deploy_data_services(cfg: PlatformConfig) -> None:
    apply_declarative_path(cfg, "platform/postgresql")
    apply_declarative_path(cfg, "platform/redis")
    kubectl(
        "rollout", "status", f"statefulset/{cfg.postgres_name}",
        "-n", cfg.platform_namespace, "--timeout=180s",
        context=cfg.context, capture=False,
    )
    kubectl(
        "rollout", "status", f"deployment/{cfg.redis_name}",
        "-n", cfg.platform_namespace, "--timeout=120s",
        context=cfg.context, capture=False,
    )


def apply_network_policies(cfg: PlatformConfig) -> None:
    apply_declarative_path(cfg, "security/networkpolicies.yaml")


def build_and_load_api_image(cfg: PlatformConfig) -> None:
    """Build the FastAPI container image and load it into Kind."""
    dockerfile = cfg.repo_root / "platform/api/Dockerfile"
    build_context = cfg.repo_root / "platform/api"
    cmd = ["docker", "build", "--progress=plain"]
    if os.name == "posix":
        cmd.append("--network=host")
    cmd.extend(["-t", cfg.api_image, "-f", str(dockerfile), str(build_context)])
    run_command(cmd, capture=False, description="build platform API image")
    run_command(
        ["kind", "load", "docker-image", cfg.api_image, "--name", cfg.cluster_name],
        capture=False,
        description="load platform API image into Kind",
    )


def deploy_api(cfg: PlatformConfig) -> None:
    apply_declarative_path(cfg, "platform/api/api-deployment.yaml")
    kubectl(
        "rollout", "status", f"deployment/{cfg.api_name}",
        "-n", cfg.platform_namespace, "--timeout=180s",
        context=cfg.context, capture=False,
    )


def enable_gateway_tls(cfg: PlatformConfig, *, rotate: bool = False) -> None:
    """Generate/reuse local self-signed TLS cert Secret and apply gateway manifest."""
    if not rotate and k8s_secret_exists(cfg.context, cfg.platform_namespace, "platform-gateway-tls"):
        logger.info("Reusing existing platform-gateway-tls Secret.")
        apply_declarative_path(cfg, "platform/gateway")
        kubectl(
            "rollout", "status", f"deployment/{cfg.gateway_name}",
            "-n", cfg.platform_namespace, "--timeout=120s",
            context=cfg.context, capture=False,
        )
        return

    with tempfile.TemporaryDirectory(prefix="enterprise-platform-tls-") as tmp:
        tmp_path = Path(tmp)
        conf_file = tmp_path / "openssl.cnf"
        key_file = tmp_path / "tls.key"
        cert_file = tmp_path / "tls.crt"
        conf_file.write_text(GATEWAY_OPENSSL_CONF, encoding="ascii")

        run_command(
            [
                "openssl", "req", "-x509", "-nodes", "-days", "825",
                "-newkey", "rsa:3072",
                "-keyout", str(key_file),
                "-out", str(cert_file),
                "-config", str(conf_file),
            ],
            description="generate gateway TLS certificate",
        )
        rendered = kubectl(
            "create", "secret", "tls", "platform-gateway-tls",
            "-n", cfg.platform_namespace,
            f"--cert={cert_file}",
            f"--key={key_file}",
            "--dry-run=client", "-o", "yaml",
            context=cfg.context,
        ).stdout
        kubectl("apply", "-f", "-", context=cfg.context, input_text=rendered)

    apply_declarative_path(cfg, "platform/gateway")
    kubectl(
        "rollout", "restart", f"deployment/{cfg.gateway_name}",
        "-n", cfg.platform_namespace,
        context=cfg.context, capture=False,
    )
    kubectl(
        "rollout", "status", f"deployment/{cfg.gateway_name}",
        "-n", cfg.platform_namespace, "--timeout=120s",
        context=cfg.context, capture=False,
    )
