"""Enterprise Platform API entrypoint and application factory."""
from __future__ import annotations

import logging
import time
import uuid
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request

from app.audit.service import initialize_audit_table
from app.auth.crypto import hash_password
from app.auth.router import router as security_router
from app.core.cache import close_cache
from app.core.config import get_settings
from app.core.database import close_pool, initialize_database
from app.core.logging import configure_logging
from app.core.metrics import record_http_request
from app.core.secrets import load_runtime_secrets
from app.health.router import router as health_router
from app.items.router import router as items_router


@asynccontextmanager
async def lifespan(_app: FastAPI):
    settings = get_settings()
    if settings.app_env != "test":
        load_runtime_secrets()
        initialize_database(hash_password)
        initialize_audit_table()
    yield
    close_cache()
    close_pool()


def create_app() -> FastAPI:
    configure_logging()
    logger = logging.getLogger("platform.api")

    application = FastAPI(
        title="Enterprise Platform API",
        description="Enterprise Cloud Platform API with JWT authentication, RBAC, and OpenBao secrets.",
        version="0.3.0",
        lifespan=lifespan,
    )
    application.include_router(health_router)
    application.include_router(security_router)
    application.include_router(items_router)

    @application.middleware("http")
    async def request_observability_middleware(request: Request, call_next):
        request_id = request.headers.get("x-request-id") or str(uuid.uuid4())
        started = time.perf_counter()
        status_code = 500
        try:
            response = await call_next(request)
            status_code = response.status_code
            response.headers["X-Request-ID"] = request_id
            return response
        finally:
            duration_s = time.perf_counter() - started
            duration_ms = round(duration_s * 1000, 2)
            record_http_request(request.method, request.url.path, status_code, duration_s)
            # Do not log query strings, headers, request bodies, or credentials.
            logger.info(
                "http_request_completed",
                extra={
                    "event": "http_request",
                    "request_id": request_id,
                    "method": request.method,
                    "path": request.url.path,
                    "status_code": status_code,
                    "duration_ms": duration_ms,
                    "client_ip": request.client.host if request.client else None,
                },
            )

    return application


app = create_app()
