
import os

os.environ.setdefault("APP_ENV", "test")

from fastapi.testclient import TestClient

from app.main import app


def test_root():
    with TestClient(app) as client:
        response = client.get("/")
        assert response.status_code == 200


def test_liveness():
    with TestClient(app) as client:
        response = client.get("/health/live")
        assert response.status_code == 200


def test_protected_items_reject_unauthenticated_requests():
    with TestClient(app) as client:
        response = client.get("/api/v1/items")
        assert response.status_code == 401


def test_invalid_login_payload_is_rejected():
    with TestClient(app) as client:
        response = client.post("/security/login", json={"username": "test-user"})
        assert response.status_code == 422
