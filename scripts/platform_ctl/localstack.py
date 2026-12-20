"""LocalStack demo lifecycle orchestration (delegates provisioning to Terraform)."""
from __future__ import annotations

import json
import logging
import urllib.request

from .config import PlatformConfig
from .runner import PlatformError, retry_until, run_command

logger = logging.getLogger("platform_ctl.localstack")

REQUIRED_OUTPUTS = ("s3_bucket_name", "sqs_queue_url", "dynamodb_table_name")


def wait_for_localstack(endpoint: str = "http://localhost:4566", *, attempts: int = 30, delay_seconds: float = 2.0) -> dict:
    """Poll LocalStack's health endpoint until it responds with valid JSON."""
    url = f"{endpoint.rstrip('/')}/_localstack/health"

    def _probe() -> dict:
        req = urllib.request.Request(url, method="GET")
        with urllib.request.urlopen(req, timeout=5) as resp:
            if resp.status != 200:
                raise PlatformError(f"LocalStack health returned HTTP {resp.status}")
            payload = json.loads(resp.read().decode("utf-8"))
            if not isinstance(payload, dict):
                raise PlatformError("LocalStack returned an empty or invalid health payload.")
            return payload

    return retry_until(
        _probe,
        predicate=lambda data: bool(data),
        attempts=attempts,
        delay_seconds=delay_seconds,
        description=f"LocalStack health at {url}",
    )


def validate_foundation(cfg: PlatformConfig, endpoint: str = "http://localhost:4566") -> dict[str, str]:
    """Verify LocalStack health and required Terraform outputs."""
    wait_for_localstack(endpoint, attempts=3, delay_seconds=1.0)
    tf_dir = cfg.repo_root / "infrastructure/terraform"
    res = run_command(
        ["terraform", f"-chdir={tf_dir}", "output", "-json"],
        description="read Terraform outputs",
    )
    outputs = json.loads(res.stdout)
    resolved: dict[str, str] = {}
    for name in REQUIRED_OUTPUTS:
        entry = outputs.get(name) or {}
        value = str(entry.get("value") or "").strip()
        if not value:
            raise PlatformError(f"Required Terraform output '{name}' is missing.")
        resolved[name] = value
        logger.info("  [OK] %s = %s", name, value)
    return resolved


def start_localstack_profile(cfg: PlatformConfig, *, endpoint: str = "http://localhost:4566") -> None:
    """Start LocalStack, apply Terraform resources, and launch the demo API."""
    logger.info("Starting LocalStack container...")
    run_command(["docker", "compose", "up", "-d", "localstack"], cwd=cfg.repo_root, capture=False, description="start LocalStack")

    logger.info("Waiting for LocalStack health endpoint...")
    wait_for_localstack(endpoint)

    tf_dir = cfg.repo_root / "infrastructure/terraform"
    logger.info("Running Terraform init and apply...")
    run_command(["terraform", f"-chdir={tf_dir}", "init", "-input=false"], capture=False, description="terraform init")
    run_command(["terraform", f"-chdir={tf_dir}", "apply", "-auto-approve", "-input=false"], capture=False, description="terraform apply")

    logger.info("Starting LocalStack demo API...")
    run_command(["docker", "compose", "up", "-d", "--build", "api"], cwd=cfg.repo_root, capture=False, description="start LocalStack API")
    logger.info("LocalStack platform started. API docs: http://localhost:8000/docs")


def stop_localstack_profile(cfg: PlatformConfig) -> None:
    """Stop Docker Compose LocalStack services."""
    run_command(["docker", "compose", "down"], cwd=cfg.repo_root, capture=False, description="stop LocalStack compose stack")
    logger.info("LocalStack platform stopped.")
