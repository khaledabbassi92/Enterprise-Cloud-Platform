"""OpenBao TLS provisioning, init/unseal recovery, KV v2 seeding, AppRole & smoke test."""
from __future__ import annotations

import base64
import json
import logging
import tempfile
import uuid
from pathlib import Path

from .config import PlatformConfig
from .credentials import (
    apply_k8s_secret,
    get_k8s_secret_value,
    k8s_secret_exists,
    write_private_json,
)
from .deployment import apply_declarative_path
from .runner import CommandResult, PlatformError, kubectl, retry_until, run_command

logger = logging.getLogger("platform_ctl.openbao")

OPENBAO_OPENSSL_CONF = """[req]
distinguished_name = dn
x509_extensions = v3_ca
prompt = no

[dn]
CN = openbao.secrets.svc.cluster.local

[v3_ca]
subjectAltName = @alt_names
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,digitalSignature,keyEncipherment,keyCertSign
extendedKeyUsage = serverAuth

[alt_names]
DNS.1 = localhost
DNS.2 = openbao
DNS.3 = openbao.secrets
DNS.4 = openbao.secrets.svc
DNS.5 = openbao.secrets.svc.cluster.local
IP.1 = 127.0.0.1
"""


def bao_exec(
    cfg: PlatformConfig,
    bao_args: list[str],
    *,
    token: str | None = None,
    check: bool = True,
    input_text: str | None = None,
) -> CommandResult:
    """Execute bao CLI inside the OpenBao pod with TLS trust configured."""
    cmd = [
        "exec", "-n", cfg.secrets_namespace, cfg.openbao.pod,
        "-c", cfg.openbao.container,
    ]
    if input_text is not None:
        cmd.append("-i")
    cmd.extend([
        "--", "env",
        f"BAO_ADDR=https://127.0.0.1:{cfg.openbao.port}",
        "BAO_CACERT=/openbao/tls/tls.crt",
    ])
    if token:
        cmd.append(f"BAO_TOKEN={token}")
    cmd.append("bao")
    cmd.extend(bao_args)
    return kubectl(*cmd, context=cfg.context, input_text=input_text, check=check)


def _ensure_openbao_tls_secrets(cfg: PlatformConfig, *, rotate: bool = False) -> None:
    tls_exists = k8s_secret_exists(cfg.context, cfg.secrets_namespace, "openbao-tls")
    ca_exists = k8s_secret_exists(cfg.context, cfg.platform_namespace, "openbao-ca")
    if tls_exists and ca_exists and not rotate:
        logger.info("Reusing existing OpenBao TLS and CA Secrets.")
        return

    with tempfile.TemporaryDirectory(prefix="enterprise-platform-openbao-tls-") as tmp:
        tmp_path = Path(tmp)
        conf_file = tmp_path / "openssl.cnf"
        key_file = tmp_path / "tls.key"
        cert_file = tmp_path / "tls.crt"
        conf_file.write_text(OPENBAO_OPENSSL_CONF, encoding="ascii")

        run_command(
            [
                "openssl", "req", "-x509", "-nodes", "-days", "825",
                "-newkey", "rsa:3072",
                "-keyout", str(key_file),
                "-out", str(cert_file),
                "-config", str(conf_file),
            ],
            description="generate OpenBao TLS certificate",
        )

        rendered_tls = kubectl(
            "create", "secret", "tls", "openbao-tls",
            "-n", cfg.secrets_namespace,
            f"--cert={cert_file}",
            f"--key={key_file}",
            "--dry-run=client", "-o", "yaml",
            context=cfg.context,
        ).stdout
        kubectl("apply", "-f", "-", context=cfg.context, input_text=rendered_tls)

        rendered_ca = kubectl(
            "create", "secret", "generic", "openbao-ca",
            "-n", cfg.platform_namespace,
            f"--from-file=ca.crt={cert_file}",
            "--dry-run=client", "-o", "yaml",
            context=cfg.context,
        ).stdout
        kubectl("apply", "-f", "-", context=cfg.context, input_text=rendered_ca)


def _get_openbao_status(cfg: PlatformConfig) -> dict:
    res = bao_exec(cfg, ["status", "-format=json"], check=False)
    if not res.stdout.strip():
        raise PlatformError(f"OpenBao status unavailable: {res.combined_output}")
    return json.loads(res.stdout)


def provision_openbao(cfg: PlatformConfig, *, rotate_tls: bool = False) -> None:
    """Provision or recover OpenBao, seed runtime secrets, and configure AppRole."""
    _ensure_openbao_tls_secrets(cfg, rotate=rotate_tls)
    apply_declarative_path(cfg, "security/openbao/openbao.yaml")
    if rotate_tls:
        kubectl(
            "rollout", "restart", f"statefulset/{cfg.openbao.name}",
            "-n", cfg.secrets_namespace,
            context=cfg.context, capture=False,
        )

    retry_until(
        lambda: kubectl(
            "get", "pod", cfg.openbao.pod, "-n", cfg.secrets_namespace,
            "-o", "jsonpath={.status.phase}",
            context=cfg.context, check=False,
        ).stdout.strip() == "Running",
        attempts=60,
        delay_seconds=2.0,
        description="OpenBao pod Running",
    )

    status = retry_until(
        lambda: _get_openbao_status(cfg),
        predicate=lambda data: isinstance(data, dict) and "initialized" in data,
        attempts=30,
        delay_seconds=2.0,
        description="OpenBao status endpoint",
    )

    recovery_file = cfg.openbao_recovery_file
    if not status.get("initialized"):
        logger.info("Initializing OpenBao (5 Shamir shares, threshold 3)...")
        init_res = bao_exec(
            cfg,
            ["operator", "init", "-key-shares=5", "-key-threshold=3", "-format=json"],
        )
        init_data = json.loads(init_res.stdout)
        write_private_json(recovery_file, init_data)
        status = _get_openbao_status(cfg)
    else:
        if not recovery_file.is_file():
            raise PlatformError(
                f"OpenBao is already initialized but recovery file is missing: {recovery_file}. "
                "Restore the recovery file; do not delete the OpenBao PVC."
            )
        init_data = json.loads(recovery_file.read_text(encoding="utf-8"))

    if status.get("sealed"):
        logger.info("Unsealing OpenBao...")
        keys = init_data.get("unseal_keys_b64") or []
        threshold = int(status.get("t", 3))
        if len(keys) < threshold:
            raise PlatformError("Recovery file does not contain enough unseal keys.")
        for key in keys[:threshold]:
            bao_exec(cfg, ["operator", "unseal", str(key)])

    kubectl(
        "rollout", "status", f"statefulset/{cfg.openbao.name}",
        "-n", cfg.secrets_namespace, "--timeout=180s",
        context=cfg.context, capture=False,
    )

    root_token = str(init_data.get("root_token") or "")
    if not root_token:
        raise PlatformError("OpenBao root token is missing from recovery file.")

    # Enable KV v2 mount if not already present.
    mounts = json.loads(bao_exec(cfg, ["secrets", "list", "-format=json"], token=root_token).stdout)
    mount_key = f"{cfg.openbao.kv_mount}/"
    if mount_key not in mounts:
        bao_exec(
            cfg,
            ["secrets", "enable", f"-path={cfg.openbao.kv_mount}", "kv-v2"],
            token=root_token,
        )

    # Install read-only platform-api policy.
    policy_hcl = cfg.openbao_policy_file.read_text(encoding="utf-8")
    bao_exec(
        cfg,
        ["policy", "write", cfg.openbao.approle_policy, "-"],
        token=root_token,
        input_text=policy_hcl,
    )

    # Seed runtime secrets from temporary staging Secret, then delete staging Secret.
    if k8s_secret_exists(cfg.context, cfg.platform_namespace, "platform-api-secrets"):
        runtime_keys = (
            "DATABASE_URL",
            "REDIS_URL",
            "JWT_SECRET",
            "BOOTSTRAP_ADMIN_USERNAME",
            "BOOTSTRAP_ADMIN_EMAIL",
            "BOOTSTRAP_ADMIN_PASSWORD",
        )
        kv_args = ["kv", "put", f"{cfg.openbao.kv_mount}/{cfg.openbao.runtime_secret_path}"]
        for key in runtime_keys:
            val = get_k8s_secret_value(cfg.context, cfg.platform_namespace, "platform-api-secrets", key)
            if not val:
                raise PlatformError(f"Staging secret platform-api-secrets missing key: {key}")
            kv_args.append(f"{key}={val}")
        bao_exec(cfg, kv_args, token=root_token)
        kubectl(
            "delete", "secret", "platform-api-secrets",
            "-n", cfg.platform_namespace, "--ignore-not-found",
            context=cfg.context,
        )

    # Enable and configure AppRole with finite secret_id_ttl.
    auth_methods = json.loads(bao_exec(cfg, ["auth", "list", "-format=json"], token=root_token).stdout)
    if "approle/" not in auth_methods:
        bao_exec(cfg, ["auth", "enable", "approle"], token=root_token)

    bao_exec(
        cfg,
        [
            "write", f"auth/approle/role/{cfg.openbao.approle_name}",
            f"token_policies={cfg.openbao.approle_policy}",
            "token_ttl=1h",
            "token_max_ttl=4h",
            f"secret_id_ttl={cfg.openbao.secret_id_ttl}",
            "secret_id_num_uses=0",
        ],
        token=root_token,
    )

    role_id = json.loads(
        bao_exec(cfg, ["read", "-format=json", f"auth/approle/role/{cfg.openbao.approle_name}/role-id"], token=root_token).stdout
    )["data"]["role_id"]
    secret_id = json.loads(
        bao_exec(cfg, ["write", "-f", "-format=json", f"auth/approle/role/{cfg.openbao.approle_name}/secret-id"], token=root_token).stdout
    )["data"]["secret_id"]

    apply_k8s_secret(
        cfg.context,
        cfg.platform_namespace,
        "platform-api-openbao-auth",
        {
            "OPENBAO_ROLE_ID": role_id,
            "OPENBAO_SECRET_ID": secret_id,
        },
    )
    logger.info("OpenBao provisioned and AppRole bootstrap Secret updated.")


def smoke_test_openbao(cfg: PlatformConfig) -> None:
    """Verify TLS trust, unseal state, AppRole login, KV read, and denied write."""
    if not cfg.openbao_recovery_file.is_file():
        raise PlatformError(f"OpenBao recovery file not found: {cfg.openbao_recovery_file}")
    recovery = json.loads(cfg.openbao_recovery_file.read_text(encoding="utf-8"))
    root_token = str(recovery.get("root_token") or "")
    if not root_token:
        raise PlatformError("OpenBao root token is missing from recovery file.")

    status = _get_openbao_status(cfg)
    if not status.get("initialized") or status.get("sealed"):
        raise PlatformError("OpenBao must be initialized and unsealed before smoke testing.")

    auth_json = kubectl(
        "get", "secret", "platform-api-openbao-auth",
        "-n", cfg.platform_namespace, "-o", "json",
        context=cfg.context,
    ).stdout
    auth_data = json.loads(auth_json)["data"]
    role_id = base64.b64decode(auth_data["OPENBAO_ROLE_ID"]).decode("utf-8")
    secret_id = base64.b64decode(auth_data["OPENBAO_SECRET_ID"]).decode("utf-8")

    marker = uuid.uuid4().hex
    smoke_path = f"{cfg.openbao.kv_mount}/platform/security-pipeline-smoke"
    api_token: str | None = None
    try:
        bao_exec(cfg, ["kv", "put", smoke_path, f"marker={marker}"], token=root_token)
        login_res = bao_exec(
            cfg,
            ["write", "-format=json", "auth/approle/login", f"role_id={role_id}", f"secret_id={secret_id}"],
        )
        api_token = str(json.loads(login_res.stdout)["auth"]["client_token"])

        db_url = bao_exec(
            cfg,
            ["kv", "get", "-field=DATABASE_URL", f"{cfg.openbao.kv_mount}/{cfg.openbao.runtime_secret_path}"],
            token=api_token,
        ).stdout.strip()
        if not db_url:
            raise PlatformError("AppRole could not read runtime DATABASE_URL.")

        read_marker = bao_exec(cfg, ["kv", "get", "-field=marker", smoke_path], token=api_token).stdout.strip()
        if read_marker != marker:
            raise PlatformError("AppRole did not read back the expected smoke-test marker.")

        denied_write = bao_exec(
            cfg, ["kv", "put", smoke_path, "unauthorized=true"], token=api_token, check=False
        )
        if denied_write.returncode == 0:
            raise PlatformError("platform-api policy unexpectedly allowed a KV write.")
    finally:
        if api_token:
            bao_exec(cfg, ["token", "revoke", "-self"], token=api_token, check=False)
        bao_exec(cfg, ["kv", "delete", smoke_path], token=root_token, check=False)

    logger.info("OpenBao TLS, unseal, KV v2, AppRole login, read, and write-denial: PASS")
