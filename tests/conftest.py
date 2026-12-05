"""Pytest setup for the platform API.

The repository root also contains an `app` package (the LocalStack demo). Put
platform/api first on sys.path and drop any already-imported `app` modules so
`app.security` resolves to the API package wherever pytest is started from.
"""

import os
import sys
from pathlib import Path

API_ROOT = str(Path(__file__).resolve().parents[1])
if sys.path[0] != API_ROOT:
    sys.path.insert(0, API_ROOT)
for _name in [m for m in sys.modules if m == "app" or m.startswith("app.")]:
    del sys.modules[_name]

# Keep unit tests isolated from a developer's live OpenBao environment.
for variable in ("OPENBAO_ADDR", "OPENBAO_ROLE_ID", "OPENBAO_SECRET_ID"):
    os.environ.pop(variable, None)

import pytest
from fastapi.testclient import TestClient

from app.main import create_app


class FakeCloud:
    def __init__(self):
        self.artifacts = {}
        self.metadata = {}
        self.events = []

    def health(self):
        return {"s3": "ok", "dynamodb": "ok", "sqs": "ok"}

    def put_artifact(self, key, content):
        self.artifacts[key] = content
        return {"key": key, "bucket": "test-bucket"}

    def list_artifacts(self):
        return sorted(self.artifacts)

    def put_metadata(self, item_id, value):
        self.metadata[item_id] = value
        return {"id": item_id}

    def get_metadata(self, item_id):
        if item_id not in self.metadata:
            return None
        return {"id": item_id, "value": self.metadata[item_id]}

    def publish_event(self, event_type, payload):
        self.events.append({"event_type": event_type, "payload": payload})
        return {"message_id": "test-message-id"}


@pytest.fixture
def cloud():
    return FakeCloud()


@pytest.fixture
def client(cloud):
    with TestClient(create_app(services=cloud)) as test_client:
        yield test_client
