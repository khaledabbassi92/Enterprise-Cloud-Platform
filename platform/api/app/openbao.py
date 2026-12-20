"""Compatibility facade forwarding to app.core.secrets."""
from __future__ import annotations

import hvac

from app.core.secrets import REQUIRED_KEYS as _REQUIRED_KEYS
from app.core.secrets import load_runtime_secrets as _load_runtime_secrets


def load_runtime_secrets() -> None:
    """Delegate to core.secrets using this module's hvac reference (test-friendly)."""
    _load_runtime_secrets(client_factory=hvac.Client)


__all__ = ["hvac", "_REQUIRED_KEYS", "load_runtime_secrets"]
