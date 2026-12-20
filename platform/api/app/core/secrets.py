"""Load runtime application credentials from OpenBao using AppRole auth.

When OPENBAO_ADDR is unset (unit tests and the standalone local demo), this
loader is a no-op. In the Kubernetes deployment it is invoked during FastAPI
lifespan startup rather than as an import-time side effect.
"""
from __future__ import annotations

import os
from typing import Any

import hvac

REQUIRED_KEYS = (
    "DATABASE_URL",
    "REDIS_URL",
    "JWT_SECRET",
    "BOOTSTRAP_ADMIN_USERNAME",
    "BOOTSTRAP_ADMIN_EMAIL",
    "BOOTSTRAP_ADMIN_PASSWORD",
)


def load_runtime_secrets(client_factory: Any = None) -> None:
    """Authenticate to OpenBao and populate the API process environment."""
    address = os.getenv("OPENBAO_ADDR")
    if not address:
        return

    role_id = os.getenv("OPENBAO_ROLE_ID", "")
    secret_id = os.getenv("OPENBAO_SECRET_ID", "")
    ca_cert = os.getenv("OPENBAO_CACERT", "/var/run/openbao/ca.crt")
    secret_path = os.getenv("OPENBAO_SECRET_PATH", "platform/runtime")

    if not role_id or not secret_id:
        raise RuntimeError("OpenBao AppRole credentials are not configured")
    if not os.path.isfile(ca_cert):
        raise RuntimeError("OpenBao CA certificate is not mounted")

    factory = client_factory or hvac.Client
    client = None
    try:
        client = factory(url=address, verify=ca_cert, timeout=5)
        client.auth.approle.login(role_id=role_id, secret_id=secret_id)
        if not client.is_authenticated():
            raise RuntimeError("OpenBao AppRole authentication was rejected")

        response = client.secrets.kv.v2.read_secret_version(
            path=secret_path,
            mount_point="secret",
        )
        values = response["data"]["data"]

        missing = [key for key in REQUIRED_KEYS if not values.get(key)]
        if missing:
            raise RuntimeError(
                "OpenBao runtime secret is missing required keys: "
                + ", ".join(missing)
            )
        if len(str(values["JWT_SECRET"])) < 32:
            raise RuntimeError("OpenBao JWT_SECRET must contain at least 32 characters")

        for key in REQUIRED_KEYS:
            os.environ[key] = str(values[key])
    except Exception as exc:
        raise RuntimeError(
            "Unable to authenticate to OpenBao or load the platform runtime secret"
        ) from exc
    finally:
        if client is not None:
            try:
                client.logout()
            except Exception:
                pass
