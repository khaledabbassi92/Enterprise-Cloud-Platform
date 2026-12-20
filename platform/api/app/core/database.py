"""Thread-safe PostgreSQL connection pooling and FastAPI dependency helpers."""
from __future__ import annotations

import os
import threading
from collections.abc import Generator
from contextlib import contextmanager
from typing import Any

import psycopg
from psycopg.rows import dict_row

from app.core.config import get_settings

try:
    from psycopg_pool import ConnectionPool
except ImportError:  # pragma: no cover - optional fallback for minimal test envs
    ConnectionPool = None  # type: ignore[assignment,misc]

_pool_lock = threading.Lock()
_pool: Any = None
_pool_dsn: str | None = None


def _ensure_pool(dsn: str) -> Any:
    global _pool, _pool_dsn
    if ConnectionPool is None:
        return None
    with _pool_lock:
        if _pool is not None and _pool_dsn == dsn:
            return _pool
        if _pool is not None:
            try:
                _pool.close()
            except Exception:
                pass
        settings = get_settings()
        _pool = ConnectionPool(
            conninfo=dsn,
            min_size=settings.db_pool_min_size,
            max_size=settings.db_pool_max_size,
            open=True,
            kwargs={"connect_timeout": 5, "row_factory": dict_row},
        )
        _pool_dsn = dsn
        return _pool


@contextmanager
def get_connection() -> Generator[Any, None, None]:
    """Yield a pooled PostgreSQL connection (or direct connection fallback)."""
    settings = get_settings()
    if settings.app_env == "test" or ConnectionPool is None:
        with psycopg.connect(
            settings.database_url,
            connect_timeout=5,
            row_factory=dict_row,
        ) as connection:
            yield connection
        return

    pool = _ensure_pool(settings.database_url)
    with pool.connection() as connection:
        yield connection


def get_db() -> Generator[Any, None, None]:
    """FastAPI dependency yielding a scoped database connection."""
    with get_connection() as connection:
        yield connection


def close_pool() -> None:
    """Close the shared connection pool during application shutdown."""
    global _pool, _pool_dsn
    with _pool_lock:
        if _pool is not None:
            try:
                _pool.close()
            finally:
                _pool = None
                _pool_dsn = None


def initialize_database(password_hasher_fn: Any) -> None:
    """Ensure baseline schema tables exist and bootstrap initial admin once."""
    with get_connection() as connection:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS items (
                id BIGSERIAL PRIMARY KEY,
                name VARCHAR(120) NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS platform_users (
                id BIGSERIAL PRIMARY KEY,
                username VARCHAR(64) UNIQUE NOT NULL,
                email VARCHAR(254) UNIQUE NOT NULL,
                password_hash TEXT NOT NULL,
                role VARCHAR(32) NOT NULL DEFAULT 'platform-user'
                    CHECK (
                        role IN (
                            'platform-user',
                            'platform-operator',
                            'platform-admin'
                        )
                    ),
                is_active BOOLEAN NOT NULL DEFAULT TRUE,
                created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS refresh_tokens (
                jti UUID PRIMARY KEY,
                user_id BIGINT NOT NULL
                    REFERENCES platform_users(id)
                    ON DELETE CASCADE,
                expires_at TIMESTAMPTZ NOT NULL,
                revoked_at TIMESTAMPTZ,
                created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
            )
            """
        )
        connection.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_refresh_tokens_user_id
            ON refresh_tokens(user_id)
            """
        )

        username = os.getenv("BOOTSTRAP_ADMIN_USERNAME")
        email = os.getenv("BOOTSTRAP_ADMIN_EMAIL")
        password = os.getenv("BOOTSTRAP_ADMIN_PASSWORD")
        if username and email and password:
            existing = connection.execute(
                "SELECT id FROM platform_users WHERE username = %s",
                (username,),
            ).fetchone()
            if existing is None:
                connection.execute(
                    """
                    INSERT INTO platform_users (
                        username, email, password_hash, role
                    )
                    VALUES (%s, %s, %s, 'platform-admin')
                    """,
                    (username, email.lower(), password_hasher_fn(password)),
                )
