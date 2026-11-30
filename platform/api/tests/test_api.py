import os

os.environ["APP_ENV"] = "test"

from fastapi.testclient import TestClient

from app.main import app


def test_root():
    with TestClient(app, raise_server_exceptions=False) as client:
        response = client.get("/")
        assert response.status_code == 200
        assert response.json()["name"] == "Enterprise Platform API"


def test_liveness():
    with TestClient(app, raise_server_exceptions=False) as client:
        response = client.get("/health/live")
        assert response.status_code == 200
        assert response.json()["status"] == "alive"


def test_invalid_item():
    with TestClient(app, raise_server_exceptions=False) as client:
        response = client.post(
            "/api/v1/items",
            json={"name": ""},
        )
        assert response.status_code == 422
