"""Command-line interface for Enterprise Cloud Platform orchestration."""
from __future__ import annotations

import argparse
import logging
import sys
from collections.abc import Sequence
from pathlib import Path

from .config import load_platform_config
from .health import print_cluster_summary
from .localstack import validate_foundation
from .openbao import smoke_test_openbao
from .orchestrator import (
    check_prerequisites,
    shutdown_platform,
    start_platform,
    verify_platform,
)
from .runner import PlatformError, configure_logging
from .validation import (
    run_config_validation,
    run_live_network_policy_tests,
    run_network_policy_model,
    run_terraform_validation,
)

logger = logging.getLogger("platform_ctl.cli")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="platform_ctl",
        description="Orchestration CLI for Enterprise Cloud Platform",
    )
    parser.add_argument("--repo-root", type=Path, default=None, help="Repository root path")
    parser.add_argument("--cluster-name", default=None, help="Override Kind cluster name")
    parser.add_argument("--verbose", "-v", action="store_true", help="Enable debug logging")

    sub = parser.add_subparsers(dest="command", required=True)

    start_p = sub.add_parser("start", help="Deploy or resume the platform")
    start_p.add_argument("--mode", choices=("kubernetes", "localstack", "all"), default="kubernetes")
    start_p.add_argument("--skip-build", action="store_true", help="Skip API Docker image build")
    start_p.add_argument("--skip-network-tests", action="store_true", help="Skip live NetworkPolicy checks")
    start_p.add_argument("--run-tests", action="store_true", help="Run Python test suites before deployment")

    stop_p = sub.add_parser("shutdown", help="Safely shut down platform preserving PVCs")
    stop_p.add_argument("--mode", choices=("kubernetes", "localstack", "all"), default="kubernetes")

    check_p = sub.add_parser("check", help="Validate prerequisites and configuration")
    check_p.add_argument("--mode", choices=("kubernetes", "localstack", "all"), default="kubernetes")

    sub.add_parser("status", help="Show cluster nodes, storage, PVCs, and workloads")

    val_p = sub.add_parser("validate", help="Run offline config, matrix, and optional Terraform checks")
    val_p.add_argument("--with-terraform", action="store_true", help="Also run terraform fmt/init/validate")
    val_p.add_argument("--with-netpol-model", action="store_true", help="Also run offline NetworkPolicy model")

    verify_p = sub.add_parser("verify", help="Run full verification suite against live cluster")
    verify_p.add_argument("--skip-network-tests", action="store_true")

    sub.add_parser("test-openbao", help="Run OpenBao AppRole and RBAC smoke test")
    sub.add_parser("verify-netpol", help="Run live NetworkPolicy enforcement checks")
    sub.add_parser("validate-localstack", help="Check LocalStack health and Terraform outputs")

    return parser


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    configure_logging(verbose=args.verbose)

    try:
        cfg = load_platform_config(repo_root=args.repo_root, cluster_name=args.cluster_name)
        if args.command == "start":
            start_platform(
                cfg,
                mode=args.mode,
                skip_build=args.skip_build,
                skip_network_tests=args.skip_network_tests,
                run_tests=args.run_tests,
            )
        elif args.command == "shutdown":
            shutdown_platform(cfg, mode=args.mode)
        elif args.command == "check":
            check_prerequisites(cfg, args.mode)
        elif args.command == "status":
            print_cluster_summary(cfg)
        elif args.command == "validate":
            run_config_validation(cfg)
            if args.with_netpol_model:
                run_network_policy_model(cfg)
            if args.with_terraform:
                run_terraform_validation(cfg)
        elif args.command == "verify":
            verify_platform(cfg, skip_network_tests=args.skip_network_tests)
        elif args.command == "test-openbao":
            smoke_test_openbao(cfg)
        elif args.command == "verify-netpol":
            run_live_network_policy_tests(cfg)
        elif args.command == "validate-localstack":
            validate_foundation(cfg)
        return 0
    except PlatformError as exc:
        logger.error("%s", exc)
        return 1
    except KeyboardInterrupt:
        logger.error("Operation cancelled by user.")
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
