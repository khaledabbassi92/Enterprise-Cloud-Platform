"""Best-effort database-backed security audit events. Never store credentials."""
from __future__ import annotations

import json
import logging
from typing import Any

from app.core.logging import SENSITIVE_KEYS

logger = logging.getLogger(__name__)


def sanitize_details(details: dict[str, Any] | None) -> dict[str, Any]:
    """Allow-list primitive fields and strip known secret keys."""
    safe_details: dict[str, Any] = {}
    for key, value in (details or {}).items():
        if key.lower() in SENSITIVE_KEYS:
            continue
        if isinstance(value, (str, int, float, bool)) or value is None:
            safe_details[key[:64]] = value
    return safe_details


def initialize_audit_table() -> None:
    from app.security import get_connection

    with get_connection() as connection:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS security_audit_logs (
                id BIGSERIAL PRIMARY KEY,
                event_type VARCHAR(100) NOT NULL,
                username VARCHAR(64),
                user_id BIGINT,
                ip_address VARCHAR(45),
                details JSONB NOT NULL DEFAULT '{}'::jsonb,
                created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
            )
            """
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS idx_security_audit_created_at "
            "ON security_audit_logs(created_at DESC)"
        )
        connection.execute(
            "CREATE INDEX IF NOT EXISTS idx_security_audit_event_type "
            "ON security_audit_logs(event_type)"
        )


def _insert_event(
    connection: Any,
    event_type: str,
    username: str | None,
    user_id: int | None,
    ip_address: str | None,
    safe_details: dict[str, Any],
) -> None:
    connection.execute(
        """
        INSERT INTO security_audit_logs (event_type, username, user_id, ip_address, details)
        VALUES (%s, %s, %s, %s, %s::jsonb)
        """,
        (event_type[:100], username, user_id, ip_address, json.dumps(safe_details)),
    )


def record_security_event(
    event_type: str,
    username: str | None = None,
    user_id: int | None = None,
    ip_address: str | None = None,
    details: dict[str, Any] | None = None,
    connection: Any = None,
) -> None:
    """Persist a sanitized audit event, optionally reusing an open DB connection."""
    safe_details = sanitize_details(details)
    try:
        if connection is not None:
            _insert_event(connection, event_type, username, user_id, ip_address, safe_details)
            return

        # Imported via app.security so unit tests monkeypatching
        # app.security.get_connection remain effective.
        from app.security import get_connection

        with get_connection() as conn:
            _insert_event(conn, event_type, username, user_id, ip_address, safe_details)
    except Exception:
        # Audit storage failure must not expose credentials or crash authentication.
        logger.exception(
            "security_audit_write_failed",
            extra={"event": "security_audit_write_failed"},
        )
