"""Synchronous FastAPI authentication & RBAC dependencies (non-blocking threadpool)."""
from __future__ import annotations

from typing import Any

from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from app.audit.service import record_security_event
from app.auth import repository
from app.auth.crypto import decode_token

bearer_scheme = HTTPBearer(auto_error=False)


def get_current_user(
    request: Request,
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
) -> dict[str, Any]:
    client_ip = request.client.host if request.client else None
    if credentials is None:
        record_security_event("authentication_missing_token", ip_address=client_ip)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing bearer token",
            headers={"WWW-Authenticate": "Bearer"},
        )

    from app.security import get_connection

    try:
        payload = decode_token(credentials.credentials)
        if payload["type"] != "access":
            raise ValueError("Not an access token")
        user_id = int(payload["sub"])
        with get_connection() as connection:
            user = repository.get_user_by_id(connection, user_id)
        if user is None or not user["is_active"]:
            raise ValueError("User not found or inactive")
        return user
    except Exception as exc:
        record_security_event(
            "authentication_failed",
            ip_address=client_ip,
            details={"reason": type(exc).__name__},
        )
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired access token",
            headers={"WWW-Authenticate": "Bearer"},
        ) from exc


def require_roles(*allowed_roles: str):
    def role_checker(
        request: Request,
        user: dict[str, Any] = Depends(get_current_user),
    ) -> dict[str, Any]:
        if user["role"] not in allowed_roles:
            record_security_event(
                "authorization_denied",
                username=user.get("username"),
                user_id=user.get("id"),
                ip_address=request.client.host if request.client else None,
                details={"required_roles": ",".join(allowed_roles)},
            )
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Insufficient permissions",
            )
        return user

    return role_checker
