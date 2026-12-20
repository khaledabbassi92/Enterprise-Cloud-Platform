"""Secure local credential generation, persistence, and Kubernetes Secret sync."""
from __future__ import annotations

import base64
import json
import os
import secrets
from pathlib import Path
from typing import Any
from urllib.parse import quote

from .config import PlatformConfig
from .runner import PlatformError, kubectl


def generate_secret(nbytes: int = 32) -> str:
    """Generate a URL-safe cryptographically strong secret."""
    if nbytes < 16:
        raise ValueError("Secret length must be at least 16 bytes")
    return secrets.token_urlsafe(nbytes)


def build_database_url(cfg: PlatformConfig, password: str) -> str:
    encoded = quote(password, safe="")
    host = f"{cfg.postgres_name}.{cfg.platform_namespace}.svc.cluster.local"
    return f"postgresql://{cfg.postgres_user}:{encoded}@{host}:{cfg.postgres_port}/{cfg.postgres_db}"


def build_redis_url(cfg: PlatformConfig, password: str) -> str:
    encoded = quote(password, safe="")
    host = f"{cfg.redis_name}.{cfg.platform_namespace}.svc.cluster.local"
    return f"redis://:{encoded}@{host}:{cfg.redis_port}/0"


def ensure_private_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)
    if os.name != "nt":
        try:
            path.chmod(0o700)
        except OSError:
            pass


def write_private_json(path: Path, payload: dict[str, Any]) -> None:
    ensure_private_dir(path.parent)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    if os.name != "nt":
        try:
            path.chmod(0o600)
        except OSError:
            pass


def read_stored_credentials(path: Path) -> dict[str, str]:
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise PlatformError(f"Stored credential file is corrupted: {path}") from exc
    return {str(k): str(v) for k, v in data.items() if v is not None}


def get_k8s_secret_value(context: str, namespace: str, name: str, key: str) -> str | None:
    res = kubectl(
        "get", "secret", name, "-n", namespace, "--ignore-not-found=true", "-o", "json",
        context=context,
        check=True,
    )
    text = res.stdout.strip()
    if not text:
        return None
    secret = json.loads(text)
    encoded = secret.get("data", {}).get(key)
    if not encoded:
        return None
    return base64.b64decode(encoded).decode("utf-8")


def k8s_secret_exists(context: str, namespace: str, name: str) -> bool:
    res = kubectl(
        "get", "secret", name, "-n", namespace, "--ignore-not-found", "-o", "name",
        context=context,
    )
    return bool(res.stdout.strip())


def apply_k8s_secret(context: str, namespace: str, name: str, values: dict[str, str]) -> None:
    cmd = ["create", "secret", "generic", name, "-n", namespace]
    for key, value in values.items():
        cmd.append(f"--from-literal={key}={value}")
    cmd.extend(["--dry-run=client", "-o", "yaml"])
    rendered = kubectl(*cmd, context=context).stdout
    kubectl("apply", "-f", "-", context=context, input_text=rendered)


def resolve_credentials(cfg: PlatformConfig, *, sync_to_cluster: bool = True) -> dict[str, str]:
    """Load/reuse existing credentials or generate fresh ones outside the repo."""
    ensure_private_dir(cfg.credential_dir)
    stored = read_stored_credentials(cfg.credentials_file)

    db_password = (
        get_k8s_secret_value(cfg.context, cfg.platform_namespace, "platform-secrets", "POSTGRES_PASSWORD")
        if sync_to_cluster
        else None
    ) or stored.get("postgres_password")

    if not db_password and sync_to_cluster:
        pvc = kubectl(
            "get", "pvc", f"postgres-data-{cfg.postgres_name}-0",
            "-n", cfg.platform_namespace, "--ignore-not-found", "-o", "name",
            context=cfg.context,
        ).stdout.strip()
        if pvc:
            raise PlatformError(
                "A PostgreSQL PVC already exists but its original password is unavailable. "
                "Restore platform-secrets/POSTGRES_PASSWORD or the local credentials file."
            )
    if not db_password:
        db_password = generate_secret(24)

    redis_password = (
        get_k8s_secret_value(cfg.context, cfg.platform_namespace, "platform-secrets", "REDIS_PASSWORD")
        if sync_to_cluster
        else None
    ) or stored.get("redis_password") or generate_secret(24)

    jwt_secret = stored.get("jwt_secret") or generate_secret(32)
    bootstrap_admin_password = stored.get("bootstrap_admin_password") or generate_secret(32)

    credentials = {
        "postgres_db": cfg.postgres_db,
        "postgres_user": cfg.postgres_user,
        "postgres_password": db_password,
        "redis_password": redis_password,
        "jwt_secret": jwt_secret,
        "bootstrap_admin_password": bootstrap_admin_password,
    }
    write_private_json(cfg.credentials_file, credentials)

    if sync_to_cluster:
        # Store only data-tier bootstrap credentials in platform-secrets.
        # JWT_SECRET and BOOTSTRAP_ADMIN_PASSWORD are staged temporarily for OpenBao.
        apply_k8s_secret(
            cfg.context,
            cfg.platform_namespace,
            "platform-secrets",
            {
                "POSTGRES_DB": cfg.postgres_db,
                "POSTGRES_USER": cfg.postgres_user,
                "POSTGRES_PASSWORD": db_password,
                "REDIS_PASSWORD": redis_password,
            },
        )
        apply_k8s_secret(
            cfg.context,
            cfg.platform_namespace,
            "platform-api-secrets",
            {
                "DATABASE_URL": build_database_url(cfg, db_password),
                "REDIS_URL": build_redis_url(cfg, redis_password),
                "JWT_SECRET": jwt_secret,
                "BOOTSTRAP_ADMIN_USERNAME": "platform-admin",
                "BOOTSTRAP_ADMIN_EMAIL": "admin@enterprise-platform.local",
                "BOOTSTRAP_ADMIN_PASSWORD": bootstrap_admin_password,
            },
        )
    return credentials
