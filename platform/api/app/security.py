
import os
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any

import jwt
import psycopg
from argon2 import PasswordHasher
from argon2.exceptions import (
    InvalidHashError,
    VerificationError,
    VerifyMismatchError,
)
from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from psycopg.rows import dict_row
from app.audit import record_security_event
from app.openbao import load_runtime_secrets

# Resolve credentials before module-level database/JWT configuration is read.
# This is a no-op for unit tests and the standalone local demo when OPENBAO_ADDR
# is not configured.
load_runtime_secrets()

DATABASE_URL = os.getenv(
    "DATABASE_URL",
    "postgresql://platform:local-dev-password@localhost:5432/platform",
)

JWT_ISSUER = os.getenv(
    "JWT_ISSUER",
    "enterprise-platform",
)

JWT_AUDIENCE = os.getenv(
    "JWT_AUDIENCE",
    "platform-api",
)

ACCESS_TOKEN_MINUTES = int(
    os.getenv("ACCESS_TOKEN_MINUTES", "15")
)

REFRESH_TOKEN_DAYS = int(
    os.getenv("REFRESH_TOKEN_DAYS", "7")
)

password_hasher = PasswordHasher()

bearer_scheme = HTTPBearer(auto_error=False)

VALID_ROLES = {
    "platform-user",
    "platform-operator",
    "platform-admin",
}


def get_jwt_secret() -> str:
    secret = os.getenv("JWT_SECRET", "")

    if len(secret) < 32:
        raise RuntimeError(
            "JWT_SECRET must contain at least 32 characters"
        )

    return secret


def get_connection():
    return psycopg.connect(
        DATABASE_URL,
        connect_timeout=5,
        row_factory=dict_row,
    )


def hash_password(password: str) -> str:
    return password_hasher.hash(password)


def verify_password(
    password: str,
    password_hash: str,
) -> bool:
    try:
        return password_hasher.verify(
            password_hash,
            password,
        )
    except (
        VerifyMismatchError,
        VerificationError,
        InvalidHashError,
    ):
        return False


def create_token(
    user: dict[str, Any],
    token_type: str,
    lifetime: timedelta,
) -> tuple[str, str]:
    now = datetime.now(timezone.utc)
    jti = str(uuid.uuid4())

    payload = {
        "iss": JWT_ISSUER,
        "aud": JWT_AUDIENCE,
        "sub": str(user["id"]),
        "username": user["username"],
        "role": user["role"],
        "type": token_type,
        "jti": jti,
        "iat": now,
        "nbf": now,
        "exp": now + lifetime,
    }

    token = jwt.encode(
        payload,
        get_jwt_secret(),
        algorithm="HS256",
    )

    return token, jti


def decode_token(token: str) -> dict[str, Any]:
    return jwt.decode(
        token,
        get_jwt_secret(),
        algorithms=["HS256"],
        issuer=JWT_ISSUER,
        audience=JWT_AUDIENCE,
        options={
            "require": [
                "iss",
                "aud",
                "sub",
                "iat",
                "nbf",
                "exp",
                "jti",
                "type",
            ],
        },
    )


def issue_token_pair(
    user: dict[str, Any],
) -> dict[str, Any]:

    access_token, _ = create_token(
        user,
        "access",
        timedelta(minutes=ACCESS_TOKEN_MINUTES),
    )

    refresh_token, refresh_jti = create_token(
        user,
        "refresh",
        timedelta(days=REFRESH_TOKEN_DAYS),
    )

    with get_connection() as connection:
        connection.execute(
            """
            INSERT INTO refresh_tokens (
                jti,
                user_id,
                expires_at
            )
            VALUES (
                %s,
                %s,
                NOW() + (%s * INTERVAL '1 day')
            )
            """,
            (
                refresh_jti,
                user["id"],
                REFRESH_TOKEN_DAYS,
            ),
        )

    return {
        "access_token": access_token,
        "refresh_token": refresh_token,
        "token_type": "bearer",
        "expires_in": ACCESS_TOKEN_MINUTES * 60,
    }


def rotate_refresh_token(token: str) -> dict[str, Any]:

    try:
        payload = decode_token(token)

        if payload["type"] != "refresh":
            raise ValueError("Not a refresh token")

        user_id = int(payload["sub"])
        jti = payload["jti"]

        with get_connection() as connection:
            revoked = connection.execute(
                """
                UPDATE refresh_tokens
                SET revoked_at = NOW()
                WHERE jti = %s
                  AND user_id = %s
                  AND revoked_at IS NULL
                  AND expires_at > NOW()
                RETURNING user_id
                """,
                (jti, user_id),
            ).fetchone()

            if revoked is None:
                raise ValueError("Refresh token revoked or invalid")

            user = connection.execute(
                """
                SELECT id, username, email, role, is_active
                FROM platform_users
                WHERE id = %s
                """,
                (user_id,),
            ).fetchone()

            if user is None or not user["is_active"]:
                raise ValueError("User inactive")

        return issue_token_pair(user)

    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired refresh token",
        ) from exc


def revoke_refresh_token(token: str) -> None:

    try:
        payload = decode_token(token)

        if payload["type"] != "refresh":
            return

        with get_connection() as connection:
            connection.execute(
                """
                UPDATE refresh_tokens
                SET revoked_at = NOW()
                WHERE jti = %s
                  AND revoked_at IS NULL
                """,
                (payload["jti"],),
            )

    except jwt.PyJWTError:
        return


async def get_current_user(
    request: Request,
    credentials: HTTPAuthorizationCredentials | None = Depends(
        bearer_scheme
    ),
) -> dict[str, Any]:

    if credentials is None:
        record_security_event("authentication_missing_token", ip_address=request.client.host if request.client else None)
        raise HTTPException(
            status_code=401,
            detail="Missing bearer token",
            headers={"WWW-Authenticate": "Bearer"},
        )

    try:
        payload = decode_token(credentials.credentials)

        if payload["type"] != "access":
            raise ValueError("Not an access token")

        user_id = int(payload["sub"])

        with get_connection() as connection:
            user = connection.execute(
                """
                SELECT id, username, email, role, is_active
                FROM platform_users
                WHERE id = %s
                """,
                (user_id,),
            ).fetchone()

        if user is None or not user["is_active"]:
            raise ValueError("User not found or inactive")

        return user

    except Exception as exc:
        record_security_event("authentication_failed", ip_address=request.client.host if request.client else None, details={"reason": type(exc).__name__})
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired access token",
            headers={"WWW-Authenticate": "Bearer"},
        ) from exc


def require_roles(*allowed_roles: str):

    async def role_checker(
        request: Request,
        user: dict[str, Any] = Depends(get_current_user),
    ) -> dict[str, Any]:

        if user["role"] not in allowed_roles:
            record_security_event("authorization_denied", username=user.get("username"), user_id=user.get("id"), ip_address=request.client.host if request.client else None, details={"required_roles": ",".join(allowed_roles)})
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Insufficient permissions",
            )

        return user

    return role_checker
