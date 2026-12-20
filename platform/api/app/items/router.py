"""Item resource endpoints using pooled PostgreSQL and cached Redis access."""
from __future__ import annotations

import json
import logging
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, Field

from app.audit.service import record_security_event
from app.auth.dependencies import require_roles
from app.core.cache import get_cache
from app.core.config import get_settings
from app.core.database import get_connection

logger = logging.getLogger("platform.api.items")
router = APIRouter(prefix="/api/v1/items", tags=["Items"])


class ItemCreate(BaseModel):
    name: Annotated[str, Field(min_length=1, max_length=120)]
    description: Annotated[str, Field(max_length=2000)] = ""


@router.get("")
def list_items(
    user: dict = Depends(require_roles("platform-user", "platform-operator", "platform-admin")),
):
    settings = get_settings()
    try:
        cache = get_cache()
        cached = cache.get(settings.cache_key_items)
        if cached is not None:
            return {"items": json.loads(cached), "source": "redis"}

        with get_connection() as connection:
            rows = connection.execute(
                """
                SELECT id, name, description, created_at
                FROM items
                ORDER BY id
                """
            ).fetchall()

        items = [{**item, "created_at": item["created_at"].isoformat()} for item in rows]
        cache.setex(settings.cache_key_items, settings.cache_ttl_seconds, json.dumps(items))
        return {"items": items, "source": "postgresql"}
    except Exception as exc:
        logger.exception("list_items_failed", extra={"event": "list_items_failed"})
        raise HTTPException(status_code=503, detail="Unable to retrieve items") from exc


@router.post("", status_code=status.HTTP_201_CREATED)
def create_item(
    item: ItemCreate,
    request: Request,
    user: dict = Depends(require_roles("platform-operator", "platform-admin")),
):
    settings = get_settings()
    try:
        with get_connection() as connection:
            created = connection.execute(
                """
                INSERT INTO items (name, description)
                VALUES (%s, %s)
                RETURNING id, name, description, created_at
                """,
                (item.name, item.description),
            ).fetchone()
            record_security_event(
                "item_created",
                username=user.get("username"),
                user_id=user.get("id"),
                ip_address=request.client.host if request.client else None,
                details={"item_id": created["id"], "name": created["name"]},
                connection=connection,
            )
        get_cache().delete(settings.cache_key_items)
        return {**created, "created_at": created["created_at"].isoformat()}
    except Exception as exc:
        logger.exception("create_item_failed", extra={"event": "create_item_failed"})
        raise HTTPException(status_code=503, detail="Unable to create item") from exc
