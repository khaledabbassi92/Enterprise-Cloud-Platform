"""Lazy Redis client lifecycle management."""
from __future__ import annotations

import threading
from typing import Any

import redis

from app.core.config import get_settings

_cache_lock = threading.Lock()
_cache: redis.Redis | None = None
_cache_url: str | None = None


def get_cache() -> Any:
    """Return a shared Redis client configured from the active REDIS_URL."""
    global _cache, _cache_url
    url = get_settings().redis_url
    with _cache_lock:
        if _cache is not None and _cache_url == url:
            return _cache
        if _cache is not None:
            try:
                _cache.close()
            except Exception:
                pass
        _cache = redis.Redis.from_url(
            url,
            decode_responses=True,
            socket_connect_timeout=2,
            socket_timeout=2,
        )
        _cache_url = url
        return _cache


def close_cache() -> None:
    """Close the shared Redis client on shutdown."""
    global _cache, _cache_url
    with _cache_lock:
        if _cache is not None:
            try:
                _cache.close()
            finally:
                _cache = None
                _cache_url = None
