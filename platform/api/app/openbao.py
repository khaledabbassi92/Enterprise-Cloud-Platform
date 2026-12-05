"""Load runtime application credentials from OpenBao using AppRole auth.

When OPENBAO_ADDR is unset (unit tests and the standalone local demo), this
module is a no-op. In the security-enabled Kubernetes deployment, credentials
are fetched before app.security is imported so its database/JWT configuration
is initialized from the retrieved values.
"""

from __future__ import annotations

import os

import hvac


def _read_secret(environment_name: str, file_environment_name: str) -> str:
    """Read a bootstrap credential from a mounted file, with env fallback for local compatibility."""
    file_path = os.getenv(file_environment_name, "")
    if file_path:
        with open(file_path, encoding="utf-8") as secret_file:
            return secret_file.read().strip()
    return os.getenv(environment_name, "")


_REQUIRED_KEYS = (
    "DATABASE_URL",
    "REDIS_URL",
    "JWT_SECRET",
    "BOOTSTRAP_ADMIN_USERNAME",
    "BOOTSTRAP_ADMIN_EMAIL",
    "BOOTSTRAP_ADMIN_PASSWORD",
)


def load_runtime_secrets() -> None:
    """Authenticate to OpenBao and populate the API process environment."""
    address = os.getenv("OPENBAO_ADDR")
    if not address:
        return

    role_id = _read_secret("OPENBAO_ROLE_ID", "OPENBAO_ROLE_ID_FILE")
    secret_id = _read_secret("OPENBAO_SECRET_ID", "OPENBAO_SECRET_ID_FILE")
    ca_cert = os.getenv("OPENBAO_CACERT", "/var/run/openbao/ca.crt")
    secret_path = os.getenv("OPENBAO_SECRET_PATH", "platform/runtime")

    if not role_id or not secret_id:
        raise RuntimeError("OpenBao AppRole credentials are not configured")
    if not os.path.isfile(ca_cert):
        raise RuntimeError("OpenBao CA certificate is not mounted")

    try:
        client = hvac.Client(url=address, verify=ca_cert, timeout=5)
        client.auth.approle.login(role_id=role_id, secret_id=secret_id)
        if not client.is_authenticated():
            raise RuntimeError("OpenBao AppRole authentication was rejected")

        response = client.secrets.kv.v2.read_secret_version(
            path=secret_path,
            mount_point="secret",
        )
        values = response["data"]["data"]
        missing = [key for key in _REQUIRED_KEYS if not values.get(key)]
        if missing:
            raise RuntimeError(
                "OpenBao runtime secret is missing required keys: "
                + ", ".join(missing)
            )
        if len(str(values["JWT_SECRET"])) < 32:
            raise RuntimeError("OpenBao JWT_SECRET must contain at least 32 characters")

        for key in _REQUIRED_KEYS:
            os.environ[key] = str(values[key])
    except Exception as exc:
        raise RuntimeError(
            "Unable to authenticate to OpenBao or load the platform runtime secret"
        ) from exc
    finally:
        try:
            client.logout()
        except Exception:
            pass
