"""The `api` and `worker` services start and pass /healthz (PLAN.md Milestone 0)."""

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.api.main import app as api_app
from app.workers.main import app as worker_app

SERVICES = [pytest.param(api_app, id="api"), pytest.param(worker_app, id="worker")]


@pytest.mark.parametrize("service", SERVICES)
def test_healthz_reports_ok(service: FastAPI) -> None:
    # The context manager runs startup and shutdown, as a real server would.
    with TestClient(service) as client:
        response = client.get("/healthz")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_api_publishes_its_openapi_schema() -> None:
    # `web/` generates its TypeScript client from this schema (doc 03).
    with TestClient(api_app) as client:
        schema = client.get("/openapi.json").json()
    assert "/healthz" in schema["paths"]
    assert schema["components"]["schemas"]["Health"]["properties"]["status"]["const"] == "ok"


@pytest.mark.parametrize("path", ["/openapi.json", "/docs", "/redoc"])
def test_worker_serves_no_schema_or_docs(path: str) -> None:
    with TestClient(worker_app) as client:
        assert client.get(path).status_code == 404
