"""Token issuance, atomic rotation, reuse detection, and revocation services."""
from __future__ import annotations

from datetime import timedelta
from typing import Any

import jwt
from fastapi import HTTPException, status

from app.audit.service import record_security_event
from app.auth import repository
from app.auth.crypto import create_token, decode_token
from app.core.config import get_settings


def _build_token_pair(connection: Any, user: dict[str, Any]) -> dict[str, Any]:
    settings = get_settings()
    access_token, _ = create_token(
        user, "access", timedelta(minutes=settings.access_token_minutes)
    )
    refresh_token, refresh_jti = create_token(
        user, "refresh", timedelta(days=settings.refresh_token_days)
    )
    repository.insert_refresh_token(
        connection, refresh_jti, user["id"], settings.refresh_token_days
    )
    return {
        "access_token": access_token,
        "refresh_token": refresh_token,
        "token_type": "bearer",
        "expires_in": settings.access_token_minutes * 60,
    }


def issue_token_pair(user: dict[str, Any], connection: Any = None) -> dict[str, Any]:
    if connection is not None:
        return _build_token_pair(connection, user)

    from app.security import get_connection

    with get_connection() as conn:
        return _build_token_pair(conn, user)


def rotate_refresh_token(token: str, ip_address: str | None = None) -> dict[str, Any]:
    """Atomically revoke the presented refresh token and issue a new pair.

    If a previously revoked refresh token is presented again, all active
    refresh tokens for that user are revoked as reuse protection.
    """
    from app.security import get_connection

    try:
        payload = decode_token(token)
        if payload["type"] != "refresh":
            raise ValueError("Not a refresh token")
        user_id = int(payload["sub"])
        jti = payload["jti"]

        with get_connection() as connection:
            revoked = repository.revoke_refresh_token_by_jti(connection, jti, user_id)
            if revoked is None:
                existing = repository.get_refresh_token_state(connection, jti, user_id)
                if existing is not None and existing["revoked_at"] is not None:
                    repository.revoke_all_user_refresh_tokens(connection, user_id)
                    record_security_event(
                        "refresh_token_reuse_detected",
                        user_id=user_id,
                        ip_address=ip_address,
                        connection=connection,
                    )
                raise ValueError("Refresh token revoked or invalid")

            user = repository.get_user_by_id(connection, user_id)
            if user is None or not user["is_active"]:
                raise ValueError("User inactive")

            return _build_token_pair(connection, user)
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired refresh token",
        ) from exc


def revoke_refresh_token(token: str) -> None:
    from app.security import get_connection

    try:
        payload = decode_token(token)
        if payload["type"] != "refresh":
            return
        with get_connection() as connection:
            repository.revoke_refresh_token_by_jti(connection, payload["jti"])
    except jwt.PyJWTError:
        return
