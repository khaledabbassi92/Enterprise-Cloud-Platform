
import json
import os
from contextlib import asynccontextmanager
from typing import Annotated

import psycopg
import redis
from fastapi import Depends, FastAPI, HTTPException, Request, status
from pydantic import BaseModel, Field
from psycopg.rows import dict_row

from app.security import (
    get_connection,
    get_current_user,
    hash_password,
    require_roles,
)
from app.security_routes import router as security_router
from app.audit import initialize_audit_table
from app.logging_config import configure_logging
import logging
import time
import uuid


DATABASE_URL = os.getenv(
    "DATABASE_URL",
    "postgresql://platform:local-dev-password@localhost:5432/platform",
)

REDIS_URL = os.getenv(
    "REDIS_URL",
    "redis://localhost:6379/0",
)

cache = redis.Redis.from_url(
    REDIS_URL,
    decode_responses=True,
    socket_connect_timeout=2,
    socket_timeout=2,
)

CACHE_KEY = "platform:items"
CACHE_TTL = 30


def initialize_database():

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
            CREATE INDEX IF NOT EXISTS
            idx_refresh_tokens_user_id
            ON refresh_tokens(user_id)
            """
        )

        # Bootstrap the first administrator only once.
        username = os.getenv("BOOTSTRAP_ADMIN_USERNAME")
        email = os.getenv("BOOTSTRAP_ADMIN_EMAIL")
        password = os.getenv("BOOTSTRAP_ADMIN_PASSWORD")

        if username and email and password:

            existing = connection.execute(
                """
                SELECT id
                FROM platform_users
                WHERE username = %s
                """,
                (username,),
            ).fetchone()

            if existing is None:
                connection.execute(
                    """
                    INSERT INTO platform_users (
                        username,
                        email,
                        password_hash,
                        role
                    )
                    VALUES (%s, %s, %s, 'platform-admin')
                    """,
                    (
                        username,
                        email.lower(),
                        hash_password(password),
                    ),
                )


@asynccontextmanager
async def lifespan(app: FastAPI):

    if os.getenv("APP_ENV") != "test":
        initialize_database()
        initialize_audit_table()

    yield

    cache.close()


configure_logging()
logger = logging.getLogger("platform.api")

app = FastAPI(
    title="Enterprise Platform API",
    description="Enterprise Cloud Platform API with JWT authentication and RBAC.",
    version="0.2.0",
    lifespan=lifespan,
)

app.include_router(security_router)


@app.middleware("http")
async def request_logging_middleware(request: Request, call_next):
    request_id = request.headers.get("x-request-id") or str(uuid.uuid4())
    started = time.perf_counter()
    status_code = 500
    try:
        response = await call_next(request)
        status_code = response.status_code
        response.headers["X-Request-ID"] = request_id
        return response
    finally:
        duration_ms = round((time.perf_counter() - started) * 1000, 2)
        # Do not log query strings, headers, request bodies, or credentials.
        logger.info(
            "http_request_completed",
            extra={"event": "http_request", "request_id": request_id,
                   "method": request.method, "path": request.url.path,
                   "status_code": status_code, "duration_ms": duration_ms,
                   "client_ip": request.client.host if request.client else None},
        )


class ItemCreate(BaseModel):
    name: Annotated[str, Field(min_length=1, max_length=120)]
    description: Annotated[str, Field(max_length=2000)] = ""


@app.get("/")
def root():
    return {
        "name": "Enterprise Platform API",
        "version": "0.2.0",
        "status": "running",
    }


@app.get("/health/live")
def liveness():
    return {"status": "alive"}


@app.get("/health/ready")
def readiness():

    try:
        with psycopg.connect(
            DATABASE_URL,
            connect_timeout=2,
        ) as connection:
            connection.execute("SELECT 1")

        cache.ping()

        return {
            "status": "ready",
            "database": "connected",
            "redis": "connected",
        }

    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Application dependencies are unavailable",
        ) from exc


@app.get("/api/v1/items")
def list_items(
    user: dict = Depends(
        require_roles(
            "platform-user",
            "platform-operator",
            "platform-admin",
        )
    ),
):

    try:
        cached = cache.get(CACHE_KEY)

        if cached is not None:
            return {
                "items": json.loads(cached),
                "source": "redis",
            }

        with psycopg.connect(
            DATABASE_URL,
            connect_timeout=5,
            row_factory=dict_row,
        ) as connection:

            rows = connection.execute(
                """
                SELECT id, name, description, created_at
                FROM items
                ORDER BY id
                """
            ).fetchall()

        items = [
            {
                **item,
                "created_at": item["created_at"].isoformat(),
            }
            for item in rows
        ]

        cache.setex(
            CACHE_KEY,
            CACHE_TTL,
            json.dumps(items),
        )

        return {
            "items": items,
            "source": "postgresql",
        }

    except Exception as exc:
        raise HTTPException(
            status_code=503,
            detail="Unable to retrieve items",
        ) from exc


@app.post(
    "/api/v1/items",
    status_code=status.HTTP_201_CREATED,
)
def create_item(
    item: ItemCreate,
    user: dict = Depends(
        require_roles(
            "platform-operator",
            "platform-admin",
        )
    ),
):

    try:
        with psycopg.connect(
            DATABASE_URL,
            connect_timeout=5,
            row_factory=dict_row,
        ) as connection:

            created = connection.execute(
                """
                INSERT INTO items (name, description)
                VALUES (%s, %s)
                RETURNING id, name, description, created_at
                """,
                (item.name, item.description),
            ).fetchone()

        cache.delete(CACHE_KEY)

        return {
            **created,
            "created_at": created["created_at"].isoformat(),
        }

    except Exception as exc:
        raise HTTPException(
            status_code=503,
            detail="Unable to create item",
        ) from exc
