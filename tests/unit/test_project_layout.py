from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ProjectLayoutTests(unittest.TestCase):
    def test_required_foundation_files_exist(self):
        required = [
            "infrastructure/docker/compose.yaml",
            "infrastructure/terraform/main.tf",
            "infrastructure/terraform/providers.tf",
            "start.ps1",
            "shutdown.ps1",
            "scripts/kubernetes/start.ps1",
            "scripts/localstack/start.ps1",
            "scripts/localstack/shutdown.ps1",
            "scripts/localstack/validate-foundation.ps1",
            ".github/workflows/ci.yml",
        ]
        for relative in required:
            with self.subTest(path=relative):
                self.assertTrue((ROOT / relative).is_file(), relative)

    def test_compose_and_terraform_are_not_empty(self):
        self.assertGreater((ROOT / "infrastructure/docker/compose.yaml").stat().st_size, 100)
        self.assertGreater((ROOT / "infrastructure/terraform/main.tf").stat().st_size, 100)


if __name__ == "__main__":
    unittest.main()
