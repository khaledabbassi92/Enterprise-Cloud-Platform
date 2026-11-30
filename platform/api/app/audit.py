import json

from app.security import get_connection


def initialize_audit_table():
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


def record_security_event(
    event_type: str,
    username: str | None = None,
    user_id: int | None = None,
    ip_address: str | None = None,
    details: dict | None = None,
):
    with get_connection() as connection:
        connection.execute(
            """
            INSERT INTO security_audit_logs (
                event_type, username, user_id, ip_address, details
            )
            VALUES (%s, %s, %s, %s, %s::jsonb)
            """,
            (
                event_type,
                username,
                user_id,
                ip_address,
                json.dumps(details or {}),
            ),
        )
