"""The schema committed for `web/` matches the API (PLAN.md Milestone 0)."""

from pathlib import Path

from app.api.openapi import schema_json

COMMITTED_SCHEMA = Path(__file__).resolve().parents[2] / "web" / "lib" / "api" / "openapi.json"


def test_committed_openapi_schema_is_current() -> None:
    # web/ generates its TypeScript types from this file. If the API changed without
    # `make client`, the front end would be type-checked against the old API.
    assert COMMITTED_SCHEMA.read_text() == schema_json(), "API schema changed: run `make client`"
