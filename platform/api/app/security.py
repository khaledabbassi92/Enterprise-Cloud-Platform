"""Compatibility facade exposing auth, RBAC, and DB helpers."""
from app.auth.crypto import (
    VALID_ROLES,
    create_token,
    decode_token,
    hash_password,
    password_hasher,
    verify_password,
)
from app.auth.dependencies import bearer_scheme, get_current_user, require_roles
from app.auth.service import issue_token_pair, revoke_refresh_token, rotate_refresh_token
from app.core.config import get_jwt_secret
from app.core.database import get_connection

__all__ = [
    "VALID_ROLES",
    "bearer_scheme",
    "create_token",
    "decode_token",
    "get_connection",
    "get_current_user",
    "get_jwt_secret",
    "hash_password",
    "issue_token_pair",
    "password_hasher",
    "require_roles",
    "revoke_refresh_token",
    "rotate_refresh_token",
    "verify_password",
]
