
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
