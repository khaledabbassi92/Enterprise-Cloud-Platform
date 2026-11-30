
import json
import os
from contextlib import asynccontextmanager
from typing import Annotated
from app.security_routes import router as security_router

import psycopg
import redis
from fastapi import FastAPI, HTTPException, status

from pydantic import BaseModel, Field
from psycopg.rows import dict_row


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


def initialize_database() -> None:
    with psycopg.connect(DATABASE_URL, connect_timeout=5) as connection:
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


@asynccontextmanager
async def lifespan(app: FastAPI):
    if os.getenv("APP_ENV") != "test":
        initialize_database()

    yield
    cache.close()


app = FastAPI(
    title="Enterprise Platform API",
    description="Core application API for the Enterprise Cloud Platform.",
    version="0.1.0",
    lifespan=lifespan,
)
app.include_router(security_router)


class ItemCreate(BaseModel):
    name: Annotated[str, Field(min_length=1, max_length=120)]
    description: Annotated[str, Field(max_length=2000)] = ""


@app.get("/")
def root():
    return {
        "name": "Enterprise Platform API",
        "version": "0.1.0",
        "status": "running",
    }


@app.get("/health/live")
def liveness():
    return {"status": "alive"}


@app.get("/health/ready")
def readiness():
    try:
        with psycopg.connect(DATABASE_URL, connect_timeout=2) as connection:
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
def list_items():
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
def create_item(item: ItemCreate):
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
