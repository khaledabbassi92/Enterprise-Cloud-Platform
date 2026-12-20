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

from platform_ctl import cli, cluster, config, credentials, localstack, netpol, runner  # noqa: E402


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



class ApiPackageIntegrityTests(unittest.TestCase):
    def test_no_api_package_shadows_sibling_module(self):
        api_app = REPO_ROOT / "platform/api/app"
        shadowed = []
        for entry in api_app.iterdir():
            if entry.is_dir() and entry.name != "__pycache__":
                sibling = api_app / f"{entry.name}.py"
                if sibling.exists():
                    shadowed.append(sibling.name)
        self.assertEqual(shadowed, [], f"Package shadows sibling module(s): {shadowed}")

    def test_audit_package_exports_expected_api(self):
        init_src = (REPO_ROOT / "platform/api/app/audit/__init__.py").read_text(encoding="utf-8")
        for symbol in ("record_security_event", "initialize_audit_table", "sanitize_details"):
            self.assertIn(symbol, init_src)


class NetpolAndLocalStackTests(unittest.TestCase):
    def test_classify_tcp_result(self):
        self.assertEqual(netpol.classify_tcp_result(0, "succeeded!")[0], "allow")
        self.assertEqual(netpol.classify_tcp_result(1, "nc: connect timed out")[0], "deny")
        self.assertEqual(netpol.classify_tcp_result(1, "Connection refused")[0], "reject")
        self.assertEqual(netpol.classify_tcp_result(1, "bad address")[0], "unknown")

    def test_build_ephemeral_probe_pod_is_hardened(self):
        pod = netpol.build_ephemeral_probe_pod("platform", "np-test-api", {"app": "platform-api"})
        self.assertFalse(pod["spec"]["automountServiceAccountToken"])
        self.assertTrue(pod["spec"]["securityContext"]["runAsNonRoot"])
        self.assertEqual(pod["spec"]["containers"][0]["readinessProbe"]["exec"]["command"], ["sh", "-c", "exit 1"])

    def test_write_evidence_report_sanitizes_pipes_and_newlines(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "report.md"
            netpol.write_evidence_report(
                out,
                [netpol.ProbeResult("A | B", "deny", "deny", "PASS", "line1\nline2|x")],
            )
            content = out.read_text(encoding="utf-8")
            self.assertIn("Summary: 1 PASS, 0 FAIL, 0 INCONCLUSIVE/ERROR", content)
            self.assertIn("A B", content)
            self.assertIn("line1 line2 x", content)

    def test_no_pwsh_calls_remain_in_platform_ctl(self):
        for py_file in (REPO_ROOT / "scripts/platform_ctl").glob("*.py"):
            self.assertNotIn('"pwsh"', py_file.read_text(encoding="utf-8"), py_file.name)

    def test_validate_foundation_checks_required_tf_outputs(self):
        cfg = config.load_platform_config(REPO_ROOT)
        fake_outputs = json.dumps(
            {
                "s3_bucket_name": {"value": "bkt"},
                "sqs_queue_url": {"value": "http://localhost/q"},
                "dynamodb_table_name": {"value": "tbl"},
            }
        )
        with mock.patch.object(localstack, "wait_for_localstack", return_value={"services": {}}),              mock.patch.object(localstack, "run_command", return_value=runner.CommandResult((), 0, fake_outputs, "")):
            resolved = localstack.validate_foundation(cfg)
            self.assertEqual(resolved["s3_bucket_name"], "bkt")

if __name__ == "__main__":
    unittest.main()
