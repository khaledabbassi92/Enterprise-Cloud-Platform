"""Compatibility facade forwarding to app.core.logging."""
from app.core.logging import SENSITIVE_KEYS, JsonFormatter, configure_logging

__all__ = ["SENSITIVE_KEYS", "JsonFormatter", "configure_logging"]
