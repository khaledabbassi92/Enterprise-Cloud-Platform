
import os

from argon2.exceptions import HashingError
from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, Field
from psycopg.errors import UniqueViolation
from typing import Literal
from app.security import (
    get_connection,
    get_current_user,
    hash_password,
    issue_token_pair,
    require_roles,
    revoke_refresh_token,
    rotate_refresh_token,
    verify_password,
)
from app.audit import record_security_event


router = APIRouter(
    prefix="/security",
    tags=["Security"],
)

class AdminCreateUserRequest(BaseModel):
    username: str = Field(
        min_length=3,
        max_length=64,
        pattern=r"^[a-zA-Z0-9_.-]+$",
    )
    email: str = Field(min_length=5, max_length=254)
    password: str = Field(min_length=12, max_length=128)
    role: Literal[
        "platform-user",
        "platform-operator",
        "platform-admin",
    ]
    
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


@router.post(
    "/register",
    status_code=status.HTTP_201_CREATED,
)
def register(data: RegisterRequest, request: Request):

    if os.getenv("ALLOW_REGISTRATION", "false").lower() != "true":
        raise HTTPException(
            status_code=403,
            detail="Public registration is disabled",
        )

    try:
        with get_connection() as connection:
            user = connection.execute(
                """
                INSERT INTO platform_users (
                    username,
                    email,
                    password_hash,
                    role
                )
                VALUES (%s, %s, %s, 'platform-user')
                RETURNING id, username, email, role
                """,
                (
                    data.username,
                    data.email.lower(),
                    hash_password(data.password),
                ),
            ).fetchone()

        record_security_event("account_registered", username=user["username"], user_id=user["id"], ip_address=request.client.host if request.client else None)
        return {
            "message": "Account created",
            "user": user,
        }

    except UniqueViolation as exc:
        raise HTTPException(
            status_code=409,
            detail="Username or email already exists",
        ) from exc

    except HashingError as exc:
        raise HTTPException(
            status_code=500,
            detail="Unable to secure account password",
        ) from exc


@router.post("/login")
def login(data: LoginRequest, request: Request):

    with get_connection() as connection:
        user = connection.execute(
            """
            SELECT id, username, email, password_hash,
                   role, is_active
            FROM platform_users
            WHERE username = %s
            """,
            (data.username,),
        ).fetchone()

    if (
        user is None
        or not user["is_active"]
        or not verify_password(
            data.password,
            user["password_hash"],
        )
    ):
        record_security_event("login_failed", username=data.username, ip_address=request.client.host if request.client else None)
        raise HTTPException(
            status_code=401,
            detail="Invalid username or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    record_security_event("login_succeeded", username=user["username"], user_id=user["id"], ip_address=request.client.host if request.client else None)
    return {
        **issue_token_pair(user),
        "user": {
            "id": user["id"],
            "username": user["username"],
            "email": user["email"],
            "role": user["role"],
        },
    }

@router.post("/users", status_code=201)
def create_platform_user(
    data: AdminCreateUserRequest,
    request: Request,
    admin: dict = Depends(
        require_roles("platform-admin")
    ),
):
    try:
        with get_connection() as connection:
            user = connection.execute(
                """
                INSERT INTO platform_users (
                    username,
                    email,
                    password_hash,
                    role
                )
                VALUES (%s, %s, %s, %s)
                RETURNING id, username, email, role
                """,
                (
                    data.username,
                    data.email.lower(),
                    hash_password(data.password),
                    data.role,
                ),
            ).fetchone()

        record_security_event("admin_created_user", username=admin["username"], user_id=admin["id"], ip_address=request.client.host if request.client else None, details={"created_username": user["username"], "assigned_role": user["role"]})
        return {
            "message": "User created",
            "user": user,
        }

    except UniqueViolation as exc:
        raise HTTPException(
            status_code=409,
            detail="Username or email already exists",
        ) from exc
        
@router.post("/refresh")
def refresh(data: RefreshRequest, request: Request):
    try:
        result = rotate_refresh_token(data.refresh_token)
    except HTTPException:
        record_security_event("refresh_token_rejected", ip_address=request.client.host if request.client else None)
        raise
    record_security_event("refresh_token_rotated", ip_address=request.client.host if request.client else None)
    return result


@router.post("/logout")
def logout(data: LogoutRequest, request: Request):

    revoke_refresh_token(data.refresh_token)
    record_security_event("logout", ip_address=request.client.host if request.client else None)

    return {
        "message": "Refresh token revoked",
    }


@router.get("/me")
async def current_identity(
    user: dict = Depends(get_current_user),
):
    return {
        "authenticated": True,
        "id": user["id"],
        "username": user["username"],
        "email": user["email"],
        "role": user["role"],
    }


@router.get("/user")
async def user_access(
    user: dict = Depends(
        require_roles(
            "platform-user",
            "platform-operator",
            "platform-admin",
        )
    ),
):
    return {
        "message": "User access granted",
        "username": user["username"],
    }


@router.get("/operator")
async def operator_access(
    user: dict = Depends(
        require_roles(
            "platform-operator",
            "platform-admin",
        )
    ),
):
    return {
        "message": "Operator access granted",
        "username": user["username"],
    }


@router.get("/admin")
async def admin_access(
    user: dict = Depends(
        require_roles("platform-admin")
    ),
):
    return {
        "message": "Administrator access granted",
        "username": user["username"],
    }
