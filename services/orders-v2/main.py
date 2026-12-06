from fastapi import FastAPI


app = FastAPI(title="orders-v2")


@app.get("/healthz")
def health():
    return {"status": "ok", "service": "orders-v2"}


@app.get("/api/orders")
def orders():
    return {
        "orders": [{"id": 101, "item": "server-rack", "status": "modernized"}],
        "served_by": "orders-v2",
        "version": "2.0-modern",
    }
