"""Liveness, readiness, metadata, and internal Prometheus metrics routes."""
from __future__ import annotations

from fastapi import APIRouter, HTTPException, Response, status

from app.core.cache import get_cache
from app.core.database import get_connection
from app.core.metrics import render_metrics

router = APIRouter(tags=["Health"])


@router.get("/")
def root():
    return {
        "name": "Enterprise Platform API",
        "version": "0.3.0",
        "status": "running",
    }


@router.get("/health/live")
def liveness():
    return {"status": "alive"}


@router.get("/health/ready")
def readiness():
    try:
        with get_connection() as connection:
            connection.execute("SELECT 1")
        get_cache().ping()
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


@router.get("/metrics", include_in_schema=False)
def metrics():
    payload, content_type = render_metrics()
    return Response(content=payload, media_type=content_type)
