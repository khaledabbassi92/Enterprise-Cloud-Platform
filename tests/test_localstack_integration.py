import os
import uuid

import pytest

from app.aws import CloudServices
from app.config import get_settings

pytestmark = pytest.mark.skipif(
    os.getenv("RUN_LOCALSTACK_TESTS") != "1",
    reason="Set RUN_LOCALSTACK_TESTS=1 after starting LocalStack and applying Terraform.",
)


def test_localstack_s3_dynamodb_and_sqs_round_trip():
    cloud = CloudServices(get_settings())
    dependencies = cloud.health()
    assert dependencies == {"s3": "ok", "dynamodb": "ok", "sqs": "ok"}

    suffix = uuid.uuid4().hex
    key = f"integration/{suffix}.txt"
    metadata_id = f"integration-{suffix}"

    stored = cloud.put_artifact(key, "integration-test")
    assert stored["key"] == key
    assert key in cloud.list_artifacts()

    cloud.put_metadata(metadata_id, {"result": "passed", "run": suffix})
    assert cloud.get_metadata(metadata_id) == {
        "id": metadata_id,
        "value": {"result": "passed", "run": suffix},
    }

    event = cloud.publish_event("integration.completed", {"run": suffix})
    assert event["message_id"]
