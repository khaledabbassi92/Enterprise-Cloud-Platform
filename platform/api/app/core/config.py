"""Dynamic runtime configuration helpers.

Values are read at call time so test monkeypatches and OpenBao startup
loading always take effect without stale import-time snapshots.
"""
from __future__ import annotations

import os
from dataclasses import dataclass

DEFAULT_DATABASE_URL = "postgresql://platform:local-dev-password@localhost:5432/platform"
DEFAULT_REDIS_URL = "redis://localhost:6379/0"


@dataclass(frozen=True)
class Settings:
    app_env: str
    database_url: str
    redis_url: str
    jwt_issuer: str
    jwt_audience: str
    access_token_minutes: int
    refresh_token_days: int
    allow_registration: bool
    log_level: str
    cache_key_items: str = "platform:items:v1"
    cache_ttl_seconds: int = 60
    db_pool_min_size: int = 1
    db_pool_max_size: int = 10


def get_settings() -> Settings:
    """Return the current effective configuration from environment variables."""
    return Settings(
        app_env=os.getenv("APP_ENV", "production"),
        database_url=os.getenv("DATABASE_URL", DEFAULT_DATABASE_URL),
        redis_url=os.getenv("REDIS_URL", DEFAULT_REDIS_URL),
        jwt_issuer=os.getenv("JWT_ISSUER", "enterprise-platform"),
        jwt_audience=os.getenv("JWT_AUDIENCE", "platform-api"),
        access_token_minutes=int(os.getenv("ACCESS_TOKEN_MINUTES", "15")),
        refresh_token_days=int(os.getenv("REFRESH_TOKEN_DAYS", "7")),
        allow_registration=os.getenv("ALLOW_REGISTRATION", "false").lower() == "true",
        log_level=os.getenv("LOG_LEVEL", "INFO").upper(),
        db_pool_min_size=int(os.getenv("DB_POOL_MIN_SIZE", "1")),
        db_pool_max_size=int(os.getenv("DB_POOL_MAX_SIZE", "10")),
    )


def get_jwt_secret() -> str:
    secret = os.getenv("JWT_SECRET", "")
    if len(secret) < 32:
        raise RuntimeError("JWT_SECRET must contain at least 32 characters")
    return secret
