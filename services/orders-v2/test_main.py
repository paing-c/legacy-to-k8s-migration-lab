from fastapi.testclient import TestClient

from main import app


client = TestClient(app)


def test_health():
    response = client.get("/healthz")

    assert response.status_code == 200
    assert response.json() == {"status": "ok", "service": "orders-v2"}


def test_orders():
    response = client.get("/api/orders")

    assert response.status_code == 200
    assert response.json() == {
        "orders": [{"id": 101, "item": "server-rack", "status": "modernized"}],
        "served_by": "orders-v2",
        "version": "2.0-modern",
    }
