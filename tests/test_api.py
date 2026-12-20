def test_liveness(client):
    response = client.get("/healthz")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_readiness(client):
    response = client.get("/readyz")
    assert response.status_code == 200
    assert response.json()["dependencies"]["s3"] == "ok"


def test_platform_info(client):
    response = client.get("/v1/platform")
    assert response.status_code == 200
    assert response.json()["services"] == ["s3", "dynamodb", "sqs"]


def test_create_and_list_artifact(client):
    created = client.post(
        "/v1/artifacts",
        json={"key": "releases/build.txt", "content": "build passed"},
    )
    assert created.status_code == 201
    assert created.json()["key"] == "releases/build.txt"
    assert client.get("/v1/artifacts").json()["artifacts"] == ["releases/build.txt"]


def test_artifact_rejects_path_traversal(client):
    response = client.post(
        "/v1/artifacts",
        json={"key": "safe/../secret.txt", "content": "no"},
    )
    assert response.status_code == 422


def test_artifact_rejects_invalid_key(client):
    response = client.post("/v1/artifacts", json={"key": "../secret", "content": "no"})
    assert response.status_code == 422


def test_metadata_round_trip(client):
    stored = client.put("/v1/metadata/build-42", json={"value": {"status": "passed"}})
    assert stored.status_code == 200
    assert client.get("/v1/metadata/build-42").json() == {
        "id": "build-42", "value": {"status": "passed"}
    }


def test_missing_metadata_returns_404(client):
    assert client.get("/v1/metadata/missing").status_code == 404


def test_event_publish(client):
    response = client.post(
        "/v1/events",
        json={"event_type": "deployment.completed", "payload": {"environment": "test"}},
    )
    assert response.status_code == 202
    assert response.json()["message_id"] == "test-message-id"


def test_metrics_endpoint(client):
    response = client.get("/metrics")
    assert response.status_code == 200
    assert "platform_http_requests_total" in response.text


def test_validation_rejects_oversized_event_type(client):
    response = client.post("/v1/events", json={"event_type": "x" * 129, "payload": {}})
    assert response.status_code == 422


def test_readiness_returns_503_when_dependency_check_fails(client, cloud):
    def unavailable():
        raise RuntimeError("dependency unavailable")

    cloud.health = unavailable
    response = client.get("/readyz")
    assert response.status_code == 503


def test_artifact_storage_failure_returns_503(client, cloud):
    def unavailable(_key, _content):
        raise RuntimeError("storage unavailable")

    cloud.put_artifact = unavailable
    response = client.post(
        "/v1/artifacts",
        json={"key": "failure/test.txt", "content": "test"},
    )
    assert response.status_code == 503
