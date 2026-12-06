from fastapi import FastAPI


app = FastAPI(title="legacy-monolith")


@app.get("/healthz")
def health():
    return {"status": "ok", "service": "legacy-monolith"}


@app.get("/api/users")
def users():
    return {
        "users": ["alice", "bob"],
        "served_by": "legacy-monolith",
        "version": "1.0-legacy",
    }


@app.get("/api/orders")
def orders():
    return {
        "orders": [{"id": 101, "item": "server-rack"}],
        "served_by": "legacy-monolith",
        "version": "1.0-legacy",
    }
