import os
from types import SimpleNamespace

import pytest

from app import openbao


def test_openbao_loader_is_noop_when_not_configured(monkeypatch):
    monkeypatch.delenv("OPENBAO_ADDR", raising=False)
    openbao.load_runtime_secrets()


def test_openbao_loader_fails_closed_without_approle_credentials(monkeypatch):
    monkeypatch.setenv("OPENBAO_ADDR", "https://openbao.example.test:8200")
    monkeypatch.delenv("OPENBAO_ROLE_ID", raising=False)
    monkeypatch.delenv("OPENBAO_SECRET_ID", raising=False)

    with pytest.raises(RuntimeError, match="AppRole credentials"):
        openbao.load_runtime_secrets()


def test_openbao_loader_populates_runtime_environment(monkeypatch, tmp_path):
    ca_file = tmp_path / "openbao-ca.crt"
    ca_file.write_text("test CA placeholder", encoding="utf-8")
    runtime_values = {
        "DATABASE_URL": "postgresql://platform:pw@postgres:5432/platform",
        "REDIS_URL": "redis://redis:6379/0",
        "JWT_SECRET": "test-secret-that-is-at-least-32-characters-long",
        "BOOTSTRAP_ADMIN_USERNAME": "platform-admin",
        "BOOTSTRAP_ADMIN_EMAIL": "admin@example.test",
        "BOOTSTRAP_ADMIN_PASSWORD": "a-strong-test-password",
    }
    monkeypatch.setenv("OPENBAO_ADDR", "https://openbao.example.test:8200")
    monkeypatch.setenv("OPENBAO_ROLE_ID", "test-role-id")
    monkeypatch.setenv("OPENBAO_SECRET_ID", "test-secret-id")
    monkeypatch.setenv("OPENBAO_CACERT", str(ca_file))
    monkeypatch.setenv("OPENBAO_SECRET_PATH", "platform/runtime")
    for key in runtime_values:
        monkeypatch.setenv(key, "preexisting-test-value")

    fake_client = SimpleNamespace(
        auth=SimpleNamespace(
            approle=SimpleNamespace(login=lambda **kwargs: {"auth": {"client_token": "fake"}})
        ),
        secrets=SimpleNamespace(
            kv=SimpleNamespace(
                v2=SimpleNamespace(
                    read_secret_version=lambda **kwargs: {"data": {"data": runtime_values}}
                )
            )
        ),
        is_authenticated=lambda: True,
        logout=lambda: None,
    )
    monkeypatch.setattr(openbao.hvac, "Client", lambda **kwargs: fake_client)

    openbao.load_runtime_secrets()

    for key, value in runtime_values.items():
        assert os.environ[key] == value
