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
        self.events.append((event_type, payload))
        return {"message_id": "test-message-id"}


@pytest.fixture
def cloud():
    return FakeCloud()


@pytest.fixture
def client(cloud):
    return TestClient(create_app(cloud))
