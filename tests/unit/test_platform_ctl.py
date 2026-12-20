"""Unit tests for the Python orchestration package (scripts/platform_ctl)."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = str(REPO_ROOT / "scripts")
if SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, SCRIPTS_DIR)

from platform_ctl import cli, cluster, config, credentials, runner  # noqa: E402


class PlatformConfigTests(unittest.TestCase):
    def test_load_platform_config_reads_repo_defaults(self):
        cfg = config.load_platform_config(REPO_ROOT)
        self.assertEqual(cfg.cluster_name, "enterprise-platform")
        self.assertEqual(cfg.platform_namespace, "platform")
        self.assertEqual(cfg.secrets_namespace, "secrets")
        self.assertEqual(cfg.api_port, 8000)
        self.assertEqual(cfg.openbao.secret_id_ttl, "720h")
        self.assertEqual(cfg.context, "kind-enterprise-platform")

    def test_load_platform_config_allows_cluster_override(self):
        cfg = config.load_platform_config(REPO_ROOT, cluster_name="ci-cluster")
        self.assertEqual(cfg.cluster_name, "ci-cluster")
        self.assertEqual(cfg.context, "kind-ci-cluster")

    def test_validate_network_matrix_passes_repo_matrix(self):
        matrix = config.validate_network_matrix(REPO_ROOT / "security/network-matrix.json")
        self.assertGreaterEqual(len(matrix["flows"]), 15)

    def test_validate_network_matrix_rejects_unknown_pod(self):
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "matrix.json"
            bad.write_text(
                json.dumps(
                    {
                        "namespaces": {"platform": {}},
                        "pods": {"api": {"namespace": "platform", "labels": {}}},
                        "flows": [
                            {
                                "name": "bad flow",
                                "source": "api",
                                "destination": "missing",
                                "port": 8000,
                                "expect": "allow",
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            with self.assertRaises(runner.PlatformError):
                config.validate_network_matrix(bad)


class CredentialsTests(unittest.TestCase):
    def test_build_urls_percent_encode_special_characters(self):
        cfg = config.load_platform_config(REPO_ROOT)
        db_url = credentials.build_database_url(cfg, "p@ss:w/rd?1")
        redis_url = credentials.build_redis_url(cfg, "r@d:is#pw")
        self.assertIn("p%40ss%3Aw%2Frd%3F1", db_url)
        self.assertIn("redis://:r%40d%3Ais%23pw@redis.platform.svc.cluster.local:6379/0", redis_url)

    def test_generate_secret_enforces_min_length(self):
        with self.assertRaises(ValueError):
            credentials.generate_secret(8)
        self.assertGreaterEqual(len(credentials.generate_secret(24)), 24)

    def test_resolve_credentials_reuses_existing_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            cred_dir = Path(tmp) / ".enterprise-platform"
            cfg = config.load_platform_config(REPO_ROOT)
            cfg = config.PlatformConfig(**{**cfg.__dict__, "credential_dir": cred_dir})
            first = credentials.resolve_credentials(cfg, sync_to_cluster=False)
            second = credentials.resolve_credentials(cfg, sync_to_cluster=False)
            self.assertEqual(first, second)
            self.assertTrue(cfg.credentials_file.is_file())


class ClusterGuardTests(unittest.TestCase):
    def test_install_calico_refuses_to_layer_over_kindnet(self):
        cfg = config.load_platform_config(REPO_ROOT)

        def fake_kubectl(*args, **kwargs):
            if args[:2] == ("config", "current-context"):
                return runner.CommandResult(args, 0, cfg.context, "")
            if "kindnet" in args:
                return runner.CommandResult(args, 0, "daemonset.apps/kindnet", "")
            return runner.CommandResult(args, 0, "", "")

        with mock.patch.object(cluster, "kubectl", side_effect=fake_kubectl):
            with self.assertRaisesRegex(runner.PlatformError, "kindnet is installed"):
                cluster.install_calico(cfg)


class CliParserTests(unittest.TestCase):
    def test_start_parser_defaults_and_flags(self):
        parser = cli.build_parser()
        args = parser.parse_args(["start", "--mode", "kubernetes", "--skip-build", "--run-tests"])
        self.assertEqual(args.command, "start")
        self.assertEqual(args.mode, "kubernetes")
        self.assertTrue(args.skip_build)
        self.assertTrue(args.run_tests)
        self.assertFalse(args.skip_network_tests)

    def test_validate_command_runs_offline_and_returns_zero(self):
        code = cli.main(["--repo-root", str(REPO_ROOT), "validate"])
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
