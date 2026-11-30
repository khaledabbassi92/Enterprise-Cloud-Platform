
from fastapi.testclient import TestClient

from app.main import app
from app.security import get_current_user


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
        response = client.post(
            "/api/v1/items",
            json={},
        )
        assert response.status_code == 401


def test_invalid_item():
    app.dependency_overrides[get_current_user] = lambda: {
        "id": "test-user",
        "username": "test-user",
        "email": "test@example.com",
        "role": "platform-admin",
        "is_active": True,
    }

    try:
        with TestClient(app) as client:
            response = client.post(
                "/api/v1/items",
                json={},
            )
            assert response.status_code == 422
    finally:
        app.dependency_overrides.clear()
