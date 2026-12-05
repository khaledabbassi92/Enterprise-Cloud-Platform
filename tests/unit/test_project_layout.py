from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ProjectLayoutTests(unittest.TestCase):
    def test_required_foundation_files_exist(self):
        required = [
            "infrastructure/docker/compose.yaml",
            "infrastructure/terraform/main.tf",
            "infrastructure/terraform/providers.tf",
            "requirements.txt",
            "automation/scripts/start.ps1",
            "automation/scripts/stop.ps1",
            "automation/scripts/wait-for-localstack.ps1",
            "automation/scripts/validate-foundation.ps1",
            ".github/workflows/ci.yml",
        ]
        for relative in required:
            with self.subTest(path=relative):
                self.assertTrue((ROOT / relative).is_file(), relative)

    def test_duplicate_terraform_provider_file_is_absent(self):
        self.assertFalse((ROOT / "infrastructure/terraform/provider.tf").exists())

    def test_root_api_dependency_manifest_exists(self):
        self.assertTrue((ROOT / "requirements.txt").is_file())

    def test_compose_and_terraform_are_not_empty(self):
        self.assertGreater((ROOT / "infrastructure/docker/compose.yaml").stat().st_size, 100)
        self.assertGreater((ROOT / "infrastructure/terraform/main.tf").stat().st_size, 100)


if __name__ == "__main__":
    unittest.main()
