"""Load and validate shared platform configuration and network matrix."""
from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .runner import PlatformError

DEFAULT_REPO_ROOT = Path(__file__).resolve().parents[2]


@dataclass(frozen=True)
class OpenBaoConfig:
    name: str
    pod: str
    container: str
    port: int
    kv_mount: str
    runtime_secret_path: str
    approle_name: str
    approle_policy: str
    secret_id_ttl: str


@dataclass(frozen=True)
class PlatformConfig:
    repo_root: Path
    cluster_name: str
    credential_dir: Path
    platform_namespace: str
    secrets_namespace: str
    api_name: str
    api_port: int
    api_image: str
    gateway_name: str
    gateway_http_port: int
    gateway_https_port: int
    postgres_name: str
    postgres_port: int
    postgres_db: str
    postgres_user: str
    redis_name: str
    redis_port: int
    openbao: OpenBaoConfig
    calico_version: str = "v3.33.0"
    local_path_version: str = "v0.0.30"

    @property
    def context(self) -> str:
        return f"kind-{self.cluster_name}"

    @property
    def credentials_file(self) -> Path:
        return self.credential_dir / "platform-credentials.json"

    @property
    def openbao_recovery_file(self) -> Path:
        return self.credential_dir / "openbao-init.json"

    @property
    def kind_config_file(self) -> Path:
        return self.repo_root / "kubernetes/config/kind-config.yaml"

    @property
    def network_policies_file(self) -> Path:
        return self.repo_root / "security/networkpolicies.yaml"

    @property
    def network_matrix_file(self) -> Path:
        return self.repo_root / "security/network-matrix.json"

    @property
    def openbao_policy_file(self) -> Path:
        return self.repo_root / "security/policies/platform-api.hcl"

    def with_cluster_name(self, cluster_name: str | None) -> PlatformConfig:
        if not cluster_name:
            return self
        return PlatformConfig(
            **{**self.__dict__, "cluster_name": cluster_name}
        )


def _require_key(mapping: dict[str, Any], key: str, section: str) -> Any:
    if key not in mapping or mapping[key] in (None, ""):
        raise PlatformError(f"Missing required config key '{section}.{key}'")
    return mapping[key]


def load_platform_config(
    repo_root: Path | None = None,
    *,
    cluster_name: str | None = None,
) -> PlatformConfig:
    """Load and validate config/platform.json."""
    root = (repo_root or DEFAULT_REPO_ROOT).resolve()
    cfg_path = root / "config/platform.json"
    if not cfg_path.is_file():
        raise PlatformError(f"Platform configuration file not found: {cfg_path}")

    try:
        raw = json.loads(cfg_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise PlatformError(f"Invalid JSON in {cfg_path}: {exc}") from exc

    namespaces = _require_key(raw, "namespaces", "root")
    services = _require_key(raw, "services", "root")
    api = _require_key(services, "api", "services")
    gateway = _require_key(services, "gateway", "services")
    postgres = _require_key(services, "postgres", "services")
    redis = _require_key(services, "redis", "services")
    bao = _require_key(services, "openbao", "services")

    cred_dir_name = str(_require_key(raw, "credentialDirName", "root"))
    home = Path(os.environ.get("HOME") or Path.home())

    cfg = PlatformConfig(
        repo_root=root,
        cluster_name=cluster_name or str(_require_key(raw, "clusterName", "root")),
        credential_dir=home / cred_dir_name,
        platform_namespace=str(_require_key(namespaces, "platform", "namespaces")),
        secrets_namespace=str(_require_key(namespaces, "secrets", "namespaces")),
        api_name=str(_require_key(api, "name", "services.api")),
        api_port=int(_require_key(api, "port", "services.api")),
        api_image=str(_require_key(api, "image", "services.api")),
        gateway_name=str(_require_key(gateway, "name", "services.gateway")),
        gateway_http_port=int(_require_key(gateway, "httpPort", "services.gateway")),
        gateway_https_port=int(_require_key(gateway, "httpsPort", "services.gateway")),
        postgres_name=str(_require_key(postgres, "name", "services.postgres")),
        postgres_port=int(_require_key(postgres, "port", "services.postgres")),
        postgres_db=str(_require_key(postgres, "db", "services.postgres")),
        postgres_user=str(_require_key(postgres, "user", "services.postgres")),
        redis_name=str(_require_key(redis, "name", "services.redis")),
        redis_port=int(_require_key(redis, "port", "services.redis")),
        openbao=OpenBaoConfig(
            name=str(_require_key(bao, "name", "services.openbao")),
            pod=str(_require_key(bao, "pod", "services.openbao")),
            container=str(_require_key(bao, "container", "services.openbao")),
            port=int(_require_key(bao, "port", "services.openbao")),
            kv_mount=str(_require_key(bao, "kvMount", "services.openbao")),
            runtime_secret_path=str(_require_key(bao, "runtimeSecretPath", "services.openbao")),
            approle_name=str(_require_key(bao, "approleName", "services.openbao")),
            approle_policy=str(_require_key(bao, "approlePolicy", "services.openbao")),
            secret_id_ttl=str(_require_key(bao, "secretIdTtl", "services.openbao")),
        ),
    )

    if cfg.openbao.port <= 0 or cfg.api_port <= 0 or cfg.postgres_port <= 0 or cfg.redis_port <= 0:
        raise PlatformError("Service ports in config/platform.json must be positive integers")
    return cfg


def validate_network_matrix(matrix_path: Path) -> dict[str, Any]:
    """Load and structurally validate security/network-matrix.json."""
    if not matrix_path.is_file():
        raise PlatformError(f"Network policy matrix not found: {matrix_path}")
    try:
        matrix = json.loads(matrix_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise PlatformError(f"Invalid JSON in {matrix_path}: {exc}") from exc

    for section in ("namespaces", "pods", "flows"):
        if section not in matrix:
            raise PlatformError(f"Network matrix missing '{section}' section")

    pods = matrix["pods"]
    namespaces = matrix["namespaces"]
    for pod_name, spec in pods.items():
        if spec.get("namespace") not in namespaces:
            raise PlatformError(
                f"Pod '{pod_name}' references unknown namespace '{spec.get('namespace')}'"
            )

    flows = matrix["flows"]
    if not flows:
        raise PlatformError("Network matrix 'flows' list cannot be empty")
    for flow in flows:
        for field in ("name", "source", "destination", "port", "expect"):
            if field not in flow:
                raise PlatformError(f"Network flow entry missing '{field}': {flow}")
        if flow["source"] not in pods or flow["destination"] not in pods:
            raise PlatformError(f"Network flow references unknown pod: {flow['name']}")
        if str(flow["expect"]).lower() not in ("allow", "deny"):
            raise PlatformError(f"Invalid expect value in flow '{flow['name']}': {flow['expect']}")
        if not isinstance(flow["port"], int) or flow["port"] <= 0:
            raise PlatformError(f"Invalid port in flow '{flow['name']}': {flow['port']}")
    return matrix
