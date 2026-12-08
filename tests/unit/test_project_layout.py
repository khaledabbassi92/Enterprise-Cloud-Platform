from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ProjectLayoutTests(unittest.TestCase):
    def test_required_foundation_files_exist(self):
        required = [
            "infrastructure/docker/compose.yaml",
            "infrastructure/terraform/main.tf",
            "infrastructure/terraform/providers.tf",
            "start-linux.sh",
            "start-windows.ps1",
            "shutdown-linux.sh",
            "shutdown-windows.ps1",
            "scripts/kubernetes/start.ps1",
            "scripts/kubernetes/apply-security-baseline.ps1",
            "scripts/localstack/start.ps1",
            "scripts/localstack/shutdown.ps1",
            "scripts/localstack/validate-foundation.ps1",
            ".github/workflows/ci.yml",
        ]
        for relative in required:
            with self.subTest(path=relative):
                self.assertTrue((ROOT / relative).is_file(), relative)

    def test_linux_lifecycle_entrypoints_are_executable_bash(self):
        for relative in ("start-linux.sh", "shutdown-linux.sh"):
            path = ROOT / relative
            with self.subTest(path=relative):
                self.assertTrue(path.stat().st_mode & 0o111, f"{relative} must be executable")
                self.assertTrue(path.read_text().startswith("#!/usr/bin/env bash"))

    def test_linux_powershell_wrappers_are_not_present(self):
        self.assertFalse((ROOT / "start-linux.ps1").exists())
        self.assertFalse((ROOT / "shutdown-linux.ps1").exists())

    def test_compose_and_terraform_are_not_empty(self):
        self.assertGreater((ROOT / "infrastructure/docker/compose.yaml").stat().st_size, 100)
        self.assertGreater((ROOT / "infrastructure/terraform/main.tf").stat().st_size, 100)


if __name__ == "__main__":
    unittest.main()
