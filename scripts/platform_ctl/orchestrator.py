"""High-level start, shutdown, check, status, and verify workflows."""
from __future__ import annotations

import logging

from .cluster import (
    ensure_kind_cluster,
    install_calico,
    install_local_path_storage,
    resume_existing_nodes,
    stop_cluster_safely,
)
from .config import PlatformConfig
from .credentials import resolve_credentials
from .deployment import (
    apply_namespaces_and_rbac,
    apply_network_policies,
    build_and_load_api_image,
    deploy_api,
    deploy_data_services,
    enable_gateway_tls,
)
from .health import (
    print_cluster_summary,
    verify_calico_and_storage,
    verify_gateway_https,
    verify_pvcs_bound,
    verify_workloads_ready,
)
from .openbao import provision_openbao, smoke_test_openbao
from .runner import check_docker_compose, check_docker_engine, require_commands, run_command
from .validation import (
    run_config_validation,
    run_live_network_policy_tests,
    run_repository_tests,
)

logger = logging.getLogger("platform_ctl.orchestrator")


def check_prerequisites(cfg: PlatformConfig, mode: str) -> None:
    tools = ["docker"]
    if mode in ("kubernetes", "all"):
        tools.extend(["kind", "kubectl", "openssl"])
    if mode in ("localstack", "all"):
        tools.extend(["terraform"])
    require_commands(tools)
    check_docker_engine()
    if mode in ("localstack", "all"):
        check_docker_compose()
    if mode in ("kubernetes", "all"):
        run_config_validation(cfg)


def start_localstack(cfg: PlatformConfig) -> None:
    """Delegate LocalStack provisioning to the existing Terraform-backed script."""
    script = cfg.repo_root / "scripts/localstack/start.ps1"
    run_command(
        ["pwsh", "-NoLogo", "-NoProfile", "-File", str(script)],
        cwd=cfg.repo_root,
        capture=False,
        description="start LocalStack profile",
    )


def stop_localstack(cfg: PlatformConfig) -> None:
    script = cfg.repo_root / "scripts/localstack/shutdown.ps1"
    run_command(
        ["pwsh", "-NoLogo", "-NoProfile", "-File", str(script)],
        cwd=cfg.repo_root,
        capture=False,
        description="stop LocalStack profile",
    )


def start_kubernetes(
    cfg: PlatformConfig,
    *,
    skip_build: bool = False,
    skip_network_tests: bool = False,
    run_tests: bool = False,
    rotate_gateway_tls: bool = False,
    rotate_openbao_tls: bool = False,
) -> None:
    if run_tests:
        logger.info("Running repository and API test suites...")
        run_repository_tests(cfg)

    logger.info("Preparing cluster '%s'...", cfg.cluster_name)
    resume_existing_nodes(cfg)
    ensure_kind_cluster(cfg)

    logger.info("Installing Calico CNI and local-path storage...")
    install_calico(cfg)
    install_local_path_storage(cfg)

    logger.info("Applying namespaces, RBAC, and bootstrap credentials...")
    apply_namespaces_and_rbac(cfg)
    resolve_credentials(cfg, sync_to_cluster=True)

    logger.info("Deploying PostgreSQL and Redis...")
    deploy_data_services(cfg)

    logger.info("Provisioning or recovering OpenBao...")
    provision_openbao(cfg, rotate_tls=rotate_openbao_tls)

    logger.info("Applying NetworkPolicies...")
    apply_network_policies(cfg)

    if not skip_build:
        logger.info("Building and loading platform API image...")
        build_and_load_api_image(cfg)
    logger.info("Deploying platform API...")
    deploy_api(cfg)

    logger.info("Configuring HTTPS gateway...")
    enable_gateway_tls(cfg, rotate=rotate_gateway_tls)

    logger.info("Running verification checks...")
    verify_calico_and_storage(cfg)
    verify_pvcs_bound(cfg)
    smoke_test_openbao(cfg)
    if not skip_network_tests:
        run_live_network_policy_tests(cfg)
    verify_gateway_https(cfg)
    verify_workloads_ready(cfg)
    print_cluster_summary(cfg)
    logger.info(
        "Enterprise Cloud Platform deployed. Credentials remain under: %s",
        cfg.credential_dir,
    )


def start_platform(
    cfg: PlatformConfig,
    *,
    mode: str = "kubernetes",
    skip_build: bool = False,
    skip_network_tests: bool = False,
    run_tests: bool = False,
) -> None:
    check_prerequisites(cfg, mode)
    if mode in ("localstack", "all"):
        start_localstack(cfg)
    if mode in ("kubernetes", "all"):
        start_kubernetes(
            cfg,
            skip_build=skip_build,
            skip_network_tests=skip_network_tests,
            run_tests=run_tests,
        )


def shutdown_platform(cfg: PlatformConfig, *, mode: str = "kubernetes") -> None:
    require_commands(["docker"] + (["kubectl"] if mode in ("kubernetes", "all") else []))
    check_docker_engine()
    if mode in ("kubernetes", "all"):
        stop_cluster_safely(cfg)
    if mode in ("localstack", "all"):
        check_docker_compose()
        stop_localstack(cfg)
    logger.info("Platform shutdown completed. Persistent volumes and credentials were preserved.")


def verify_platform(cfg: PlatformConfig, *, skip_network_tests: bool = False) -> None:
    run_config_validation(cfg)
    run_repository_tests(cfg)
    verify_calico_and_storage(cfg)
    verify_pvcs_bound(cfg)
    smoke_test_openbao(cfg)
    if not skip_network_tests:
        run_live_network_policy_tests(cfg)
    verify_gateway_https(cfg)
    verify_workloads_ready(cfg)
    logger.info("All configured security and deployment checks passed.")
