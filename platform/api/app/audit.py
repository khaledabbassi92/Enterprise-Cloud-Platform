"""Best-effort database-backed security audit events. Never store credentials."""
import json
import logging

logger = logging.getLogger(__name__)


def initialize_audit_table():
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
        connection.execute("CREATE INDEX IF NOT EXISTS idx_security_audit_created_at ON security_audit_logs(created_at DESC)")
        connection.execute("CREATE INDEX IF NOT EXISTS idx_security_audit_event_type ON security_audit_logs(event_type)")


def record_security_event(event_type: str, username: str | None = None,
                          user_id: int | None = None, ip_address: str | None = None,
                          details: dict | None = None) -> None:
    # Allow-list detail fields to prevent accidental credential persistence.
    safe_details = {}
    for key, value in (details or {}).items():
        if key.lower() in {"password", "password_hash", "token", "access_token", "refresh_token", "authorization", "secret", "jwt"}:
            continue
        if isinstance(value, (str, int, float, bool)) or value is None:
            safe_details[key[:64]] = value
    try:
        from app.security import get_connection
        with get_connection() as connection:
            connection.execute(
                """INSERT INTO security_audit_logs (event_type, username, user_id, ip_address, details)
                   VALUES (%s, %s, %s, %s, %s::jsonb)""",
                (event_type[:100], username, user_id, ip_address, json.dumps(safe_details)),
            )
    except Exception:
        # Audit storage failure must not expose credentials or crash authentication.
        logger.exception("security_audit_write_failed", extra={"event": "security_audit_write_failed"})
