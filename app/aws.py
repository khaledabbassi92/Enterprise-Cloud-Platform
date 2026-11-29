import json
from typing import Any

import boto3
from botocore.config import Config

from app.config import Settings


class CloudServices:
    """Adapter for AWS-compatible APIs; LocalStack is used in local development."""

    def __init__(self, settings: Settings, session: Any = None):
        self.settings = settings
        self.session = session or boto3.session.Session(
            aws_access_key_id="test",
            aws_secret_access_key="test",
            region_name=settings.aws_region,
        )
        self.config = Config(retries={"max_attempts": 2, "mode": "standard"})

    def _client(self, service: str):
        return self.session.client(
            service,
            endpoint_url=self.settings.aws_endpoint_url,
            region_name=self.settings.aws_region,
            config=self.config,
        )

    def health(self) -> dict[str, str]:
        self._client("s3").head_bucket(Bucket=self.settings.artifacts_bucket)
        self._client("dynamodb").describe_table(TableName=self.settings.metadata_table)
        self._client("sqs").get_queue_url(QueueName=self.settings.events_queue)
        return {"s3": "ok", "dynamodb": "ok", "sqs": "ok"}

    def put_artifact(self, key: str, content: str) -> dict[str, str]:
        self._client("s3").put_object(
            Bucket=self.settings.artifacts_bucket,
            Key=key,
            Body=content.encode("utf-8"),
            ContentType="text/plain; charset=utf-8",
        )
        return {"key": key, "bucket": self.settings.artifacts_bucket}

    def list_artifacts(self) -> list[str]:
        response = self._client("s3").list_objects_v2(Bucket=self.settings.artifacts_bucket)
        return sorted(item["Key"] for item in response.get("Contents", []))

    def put_metadata(self, item_id: str, value: dict[str, Any]) -> dict[str, str]:
        self._client("dynamodb").put_item(
            TableName=self.settings.metadata_table,
            Item={"id": {"S": item_id}, "document": {"S": json.dumps(value)}},
        )
        return {"id": item_id}

    def get_metadata(self, item_id: str) -> dict[str, Any] | None:
        response = self._client("dynamodb").get_item(
            TableName=self.settings.metadata_table,
            Key={"id": {"S": item_id}},
            ConsistentRead=True,
        )
        item = response.get("Item")
        if not item:
            return None
        return {"id": item_id, "value": json.loads(item["document"]["S"])}

    def publish_event(self, event_type: str, payload: dict[str, Any]) -> dict[str, str]:
        queue = self._client("sqs").get_queue_url(QueueName=self.settings.events_queue)["QueueUrl"]
        response = self._client("sqs").send_message(
            QueueUrl=queue,
            MessageBody=json.dumps({"event_type": event_type, "payload": payload}),
        )
        return {"message_id": response["MessageId"]}
