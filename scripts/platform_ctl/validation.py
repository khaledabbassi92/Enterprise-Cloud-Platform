"""Offline config, manifest, NetworkPolicy model, test, and Terraform validation."""
from __future__ import annotations

import logging
import sys

from .config import PlatformConfig, validate_network_matrix
from .cluster import verify_kind_config_disables_default_cni
from .runner import PlatformError, run_command

logger = logging.getLogger("platform_ctl.validation")


def run_config_validation(cfg: PlatformConfig) -> None:
    """Validate platform configuration, Kind CNI requirement, and network matrix."""
    verify_kind_config_disables_default_cni(cfg)
    matrix = validate_network_matrix(cfg.network_matrix_file)
    logger.info(
        "Validated config/platform.json, kind-config.yaml, and network-matrix.json (%d flows).",
        len(matrix["flows"]),
    )


def run_network_policy_model(cfg: PlatformConfig) -> None:
    """Execute the shared offline NetworkPolicy flow evaluator."""
    script = cfg.repo_root / "scripts/verification/check-netpol-model.py"
    run_command([sys.executable, str(script)], cwd=cfg.repo_root, capture=False, description="network policy model")


def run_repository_tests(cfg: PlatformConfig) -> None:
    """Compile Python modules and run repository and API tests."""
    run_command(
        [sys.executable, "-m", "compileall", "-q", "app", "platform/api/app", "scripts/platform_ctl"],
        cwd=cfg.repo_root,
        description="compile Python packages",
    )
    run_command(
        [sys.executable, "-m", "pytest", "-q", "tests"],
        cwd=cfg.repo_root,
        capture=False,
        description="repository tests",
    )
    run_command(
        [sys.executable, "-m", "pytest", "-q", "tests"],
        cwd=cfg.repo_root / "platform/api",
        capture=False,
        description="platform API tests",
    )


def run_terraform_validation(cfg: PlatformConfig) -> None:
    """Validate Terraform configuration without replacing Terraform."""
    tf_dir = cfg.repo_root / "infrastructure/terraform"
    run_command(["terraform", f"-chdir={tf_dir}", "fmt", "-check", "-recursive"], capture=False, description="terraform fmt")
    run_command(["terraform", f"-chdir={tf_dir}", "init", "-backend=false", "-input=false"], capture=False, description="terraform init")
    run_command(["terraform", f"-chdir={tf_dir}", "validate"], capture=False, description="terraform validate")


def run_live_network_policy_tests(cfg: PlatformConfig) -> None:
    """Run live NetworkPolicy enforcement checks using the existing verifier script."""
    script = cfg.repo_root / "scripts/verification/verify-network-policies.ps1"
    if not script.is_file():
        raise PlatformError(f"NetworkPolicy verifier not found: {script}")
    run_command(
        ["pwsh", "-NoLogo", "-NoProfile", "-File", str(script)],
        cwd=cfg.repo_root,
        capture=False,
        description="live NetworkPolicy verification",
    )
