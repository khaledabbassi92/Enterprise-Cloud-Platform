"""Database repository for users and refresh tokens."""
from __future__ import annotations

from typing import Any


def get_user_by_username(connection: Any, username: str) -> dict[str, Any] | None:
    return connection.execute(
        """
        SELECT id, username, email, password_hash, role, is_active
        FROM platform_users
        WHERE username = %s
        """,
        (username,),
    ).fetchone()


def get_user_by_id(connection: Any, user_id: int) -> dict[str, Any] | None:
    return connection.execute(
        """
        SELECT id, username, email, role, is_active
        FROM platform_users
        WHERE id = %s
        """,
        (user_id,),
    ).fetchone()


def create_user(
    connection: Any,
    username: str,
    email: str,
    password_hash: str,
    role: str,
) -> dict[str, Any]:
    return connection.execute(
        """
        INSERT INTO platform_users (username, email, password_hash, role)
        VALUES (%s, %s, %s, %s)
        RETURNING id, username, email, role
        """,
        (username, email.lower(), password_hash, role),
    ).fetchone()


def insert_refresh_token(
    connection: Any,
    jti: str,
    user_id: int,
    refresh_token_days: int,
) -> None:
    connection.execute(
        """
        INSERT INTO refresh_tokens (jti, user_id, expires_at)
        VALUES (%s, %s, NOW() + (%s * INTERVAL '1 day'))
        """,
        (jti, user_id, refresh_token_days),
    )


def revoke_refresh_token_by_jti(connection: Any, jti: str, user_id: int | None = None) -> dict[str, Any] | None:
    if user_id is not None:
        return connection.execute(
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
    return connection.execute(
        """
        UPDATE refresh_tokens
        SET revoked_at = NOW()
        WHERE jti = %s
          AND revoked_at IS NULL
        RETURNING user_id
        """,
        (jti,),
    ).fetchone()


def revoke_all_user_refresh_tokens(connection: Any, user_id: int) -> None:
    """Revoke every active refresh token for a user (used on reuse detection)."""
    connection.execute(
        """
        UPDATE refresh_tokens
        SET revoked_at = NOW()
        WHERE user_id = %s
          AND revoked_at IS NULL
        """,
        (user_id,),
    )


def get_refresh_token_state(connection: Any, jti: str, user_id: int) -> dict[str, Any] | None:
    return connection.execute(
        """
        SELECT jti, user_id, revoked_at, expires_at
        FROM refresh_tokens
        WHERE jti = %s AND user_id = %s
        """,
        (jti, user_id),
    ).fetchone()
