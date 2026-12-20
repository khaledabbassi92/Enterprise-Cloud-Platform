from typing import Any

from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from pydantic import BaseModel, Field

from app.aws import CloudServices
from app.config import get_settings

REQUESTS = Counter("platform_http_requests_total", "HTTP requests", ["method", "path", "status"])
LATENCY = Histogram("platform_http_request_duration_seconds", "HTTP request duration")


class ArtifactRequest(BaseModel):
    key: str = Field(min_length=1, max_length=512, pattern=r"^[A-Za-z0-9][A-Za-z0-9._/-]*$")
    content: str = Field(max_length=1_000_000)


class MetadataRequest(BaseModel):
    value: dict[str, Any]


class EventRequest(BaseModel):
    event_type: str = Field(min_length=1, max_length=128)
    payload: dict[str, Any] = Field(default_factory=dict)


def create_app(services: CloudServices | None = None) -> FastAPI:
    settings = get_settings()
    cloud = services or CloudServices(settings)
    application = FastAPI(
        title=settings.app_name,
        version=settings.app_version,
        description="Local-first platform API backed by S3, DynamoDB and SQS-compatible services.",
    )
    application.state.cloud = cloud

    @application.middleware("http")
    async def observe_requests(request: Request, call_next):
        with LATENCY.time():
            response = await call_next(request)
        REQUESTS.labels(request.method, request.url.path, str(response.status_code)).inc()
        return response

    @application.get("/healthz", tags=["operations"])
    def liveness():
        return {"status": "ok"}

    @application.get("/readyz", tags=["operations"])
    def readiness():
        try:
            return {"status": "ready", "dependencies": cloud.health()}
        except Exception as exc:
            raise HTTPException(
                status_code=503, detail="One or more cloud dependencies are unavailable"
            ) from exc

    @application.get("/metrics", include_in_schema=False)
    def metrics():
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    @application.get("/v1/platform", tags=["platform"])
    def platform_info():
        return {
            "name": settings.app_name,
            "version": settings.app_version,
            "region": settings.aws_region,
            "services": ["s3", "dynamodb", "sqs"],
            "mode": "local-first",
        }

    @application.post("/v1/artifacts", status_code=201, tags=["artifacts"])
    def create_artifact(body: ArtifactRequest):
        if ".." in body.key.split("/"):
            raise HTTPException(status_code=422, detail="Artifact key cannot traverse directories")
        try:
            return cloud.put_artifact(body.key, body.content)
        except Exception as exc:
            raise HTTPException(status_code=503, detail="Artifact storage is unavailable") from exc

    @application.get("/v1/artifacts", tags=["artifacts"])
    def get_artifacts():
        try:
            return {"artifacts": cloud.list_artifacts()}
        except Exception as exc:
            raise HTTPException(status_code=503, detail="Artifact storage is unavailable") from exc

    @application.put("/v1/metadata/{item_id}", tags=["metadata"])
    def put_metadata(item_id: str, body: MetadataRequest):
        if not item_id or len(item_id) > 256:
            raise HTTPException(status_code=422, detail="Invalid metadata identifier")
        try:
            return cloud.put_metadata(item_id, body.value)
        except Exception as exc:
            raise HTTPException(status_code=503, detail="Metadata storage is unavailable") from exc

    @application.get("/v1/metadata/{item_id}", tags=["metadata"])
    def get_metadata(item_id: str):
        try:
            item = cloud.get_metadata(item_id)
            if item is None:
                raise HTTPException(status_code=404, detail="Metadata item not found")
            return item
        except HTTPException:
            raise
        except Exception as exc:
            raise HTTPException(status_code=503, detail="Metadata storage is unavailable") from exc

    @application.post("/v1/events", status_code=202, tags=["events"])
    def create_event(body: EventRequest):
        try:
            return cloud.publish_event(body.event_type, body.payload)
        except Exception as exc:
            raise HTTPException(status_code=503, detail="Event queue is unavailable") from exc

    return application


app = create_app()
