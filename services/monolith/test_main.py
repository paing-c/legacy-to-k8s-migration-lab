from fastapi.testclient import TestClient

from main import app


client = TestClient(app)


def test_health():
    response = client.get("/healthz")

    assert response.status_code == 200
    assert response.json() == {"status": "ok", "service": "legacy-monolith"}


def test_users():
    response = client.get("/api/users")

    assert response.status_code == 200
    assert response.json() == {
        "users": ["alice", "bob"],
        "served_by": "legacy-monolith",
        "version": "1.0-legacy",
    }


def test_orders():
    response = client.get("/api/orders")

    assert response.status_code == 200
    assert response.json() == {
        "orders": [{"id": 101, "item": "server-rack"}],
        "served_by": "legacy-monolith",
        "version": "1.0-legacy",
    }
