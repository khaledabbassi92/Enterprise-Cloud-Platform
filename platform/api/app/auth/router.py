"""Security, authentication, token lifecycle, and RBAC routes."""
from __future__ import annotations

from typing import Literal

from argon2.exceptions import HashingError
from fastapi import APIRouter, Depends, HTTPException, Request, status
from psycopg.errors import UniqueViolation
from pydantic import BaseModel, Field

from app.audit.service import record_security_event
from app.auth import repository
from app.auth.crypto import hash_password, verify_password
from app.auth.dependencies import get_current_user, require_roles
from app.auth.service import issue_token_pair, revoke_refresh_token, rotate_refresh_token
from app.core.config import get_settings

router = APIRouter(prefix="/security", tags=["Security"])


class AdminCreateUserRequest(BaseModel):
    username: str = Field(min_length=3, max_length=64, pattern=r"^[a-zA-Z0-9_.-]+$")
    email: str = Field(min_length=5, max_length=254)
    password: str = Field(min_length=12, max_length=128)
    role: Literal["platform-user", "platform-operator", "platform-admin"]


class RegisterRequest(BaseModel):
    username: str = Field(min_length=3, max_length=64, pattern=r"^[a-zA-Z0-9_.-]+$")
    email: str = Field(min_length=5, max_length=254)
    password: str = Field(min_length=12, max_length=128)


class LoginRequest(BaseModel):
    username: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=1, max_length=128)


class RefreshRequest(BaseModel):
    refresh_token: str = Field(min_length=1)


class LogoutRequest(BaseModel):
    refresh_token: str = Field(min_length=1)


@router.post("/register", status_code=status.HTTP_201_CREATED)
def register(data: RegisterRequest, request: Request):
    from app.security import get_connection

    if not get_settings().allow_registration:
        raise HTTPException(status_code=403, detail="Public registration is disabled")

    ip_address = request.client.host if request.client else None
    try:
        with get_connection() as connection:
            user = repository.create_user(
                connection,
                data.username,
                data.email,
                hash_password(data.password),
                "platform-user",
            )
            record_security_event(
                "account_registered",
                username=user["username"],
                user_id=user["id"],
                ip_address=ip_address,
                connection=connection,
            )
        return {"message": "Account created", "user": user}
    except UniqueViolation as exc:
        raise HTTPException(status_code=409, detail="Username or email already exists") from exc
    except HashingError as exc:
        raise HTTPException(status_code=500, detail="Unable to secure account password") from exc


@router.post("/login")
def login(data: LoginRequest, request: Request):
    from app.security import get_connection

    ip_address = request.client.host if request.client else None
    with get_connection() as connection:
        user = repository.get_user_by_username(connection, data.username)
        if (
            user is None
            or not user["is_active"]
            or not verify_password(data.password, user["password_hash"])
        ):
            record_security_event(
                "login_failed",
                username=data.username,
                ip_address=ip_address,
                connection=connection,
            )
            raise HTTPException(
                status_code=401,
                detail="Invalid username or password",
                headers={"WWW-Authenticate": "Bearer"},
            )

        tokens = issue_token_pair(user, connection=connection)
        record_security_event(
            "login_succeeded",
            username=user["username"],
            user_id=user["id"],
            ip_address=ip_address,
            connection=connection,
        )
        return {
            **tokens,
            "user": {
                "id": user["id"],
                "username": user["username"],
                "email": user["email"],
                "role": user["role"],
            },
        }


@router.post("/users", status_code=status.HTTP_201_CREATED)
def create_platform_user(
    data: AdminCreateUserRequest,
    request: Request,
    admin: dict = Depends(require_roles("platform-admin")),
):
    from app.security import get_connection

    ip_address = request.client.host if request.client else None
    try:
        with get_connection() as connection:
            user = repository.create_user(
                connection,
                data.username,
                data.email,
                hash_password(data.password),
                data.role,
            )
            record_security_event(
                "admin_created_user",
                username=admin["username"],
                user_id=admin["id"],
                ip_address=ip_address,
                details={
                    "created_username": user["username"],
                    "assigned_role": user["role"],
                },
                connection=connection,
            )
        return {"message": "User created", "user": user}
    except UniqueViolation as exc:
        raise HTTPException(status_code=409, detail="Username or email already exists") from exc
    except HashingError as exc:
        raise HTTPException(status_code=500, detail="Unable to secure account password") from exc


@router.post("/refresh")
def refresh(data: RefreshRequest, request: Request):
    ip_address = request.client.host if request.client else None
    try:
        result = rotate_refresh_token(data.refresh_token, ip_address=ip_address)
    except HTTPException:
        record_security_event("refresh_token_rejected", ip_address=ip_address)
        raise
    record_security_event("refresh_token_rotated", ip_address=ip_address)
    return result


@router.post("/logout")
def logout(data: LogoutRequest, request: Request):
    revoke_refresh_token(data.refresh_token)
    record_security_event("logout", ip_address=request.client.host if request.client else None)
    return {"message": "Refresh token revoked"}


@router.get("/me")
def current_identity(user: dict = Depends(get_current_user)):
    return {
        "authenticated": True,
        "id": user["id"],
        "username": user["username"],
        "email": user["email"],
        "role": user["role"],
    }


@router.get("/user")
def user_access(
    user: dict = Depends(require_roles("platform-user", "platform-operator", "platform-admin")),
):
    return {"message": "User access granted", "username": user["username"]}


@router.get("/operator")
def operator_access(user: dict = Depends(require_roles("platform-operator", "platform-admin"))):
    return {"message": "Operator access granted", "username": user["username"]}


@router.get("/admin")
def admin_access(user: dict = Depends(require_roles("platform-admin"))):
    return {"message": "Administrator access granted", "username": user["username"]}
