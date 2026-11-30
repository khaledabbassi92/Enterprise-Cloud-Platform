
import os
from datetime import timedelta

import pytest

os.environ["DATABASE_URL"] = (
    "postgresql://platform:local-dev-password@localhost:5432/platform"
)

from app.security import (
    create_token,
    decode_token,
    hash_password,
    verify_password,
)


@pytest.fixture(autouse=True)
def jwt_secret(monkeypatch):
    monkeypatch.setenv(
        "JWT_SECRET",
        "test-secret-that-is-at-least-32-characters-long",
    )


def test_password_hash_is_not_plaintext():
    password = "Strong-Test-Password-123!"

    hashed = hash_password(password)

    assert hashed != password
    assert verify_password(password, hashed)
    assert not verify_password("wrong-password", hashed)


def test_access_token_creation_and_validation():
    user = {
        "id": 1,
        "username": "test-admin",
        "role": "platform-admin",
    }

    token, _ = create_token(
        user,
        "access",
        timedelta(minutes=15),
    )

    payload = decode_token(token)

    assert payload["sub"] == "1"
    assert payload["username"] == "test-admin"
    assert payload["role"] == "platform-admin"
    assert payload["type"] == "access"


def test_refresh_token_has_correct_type():
    user = {
        "id": 2,
        "username": "test-user",
        "role": "platform-user",
    }

    token, _ = create_token(
        user,
        "refresh",
        timedelta(days=7),
    )

    payload = decode_token(token)

    assert payload["type"] == "refresh"
    assert payload["sub"] == "2"


def test_invalid_token_is_rejected():
    with pytest.raises(Exception):
        decode_token("this-is-not-a-valid-token")


def test_audit_event_does_not_persist_credentials(monkeypatch):
    import json

    from app import audit

    class FakeConnection:
        params = None

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def execute(self, _query, params):
            self.params = params

    fake = FakeConnection()
    monkeypatch.setattr("app.security.get_connection", lambda: fake)

    audit.record_security_event(
        "login_failed",
        username="test-user",
        details={
            "reason": "invalid_credentials",
            "password": "must-not-be-stored",
            "refresh_token": "must-not-be-stored-either",
        },
    )

    stored_details = json.loads(fake.params[4])
    assert stored_details == {"reason": "invalid_credentials"}
    assert "must-not-be-stored" not in fake.params[4]
