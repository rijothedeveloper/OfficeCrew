"""The `api` service: `uvicorn app.api.main:app`.

A JSON API with an OpenAPI schema at /openapi.json; the Next.js app in `web/` uses a
TypeScript client generated from that schema (doc 03, Web front end).
"""

from fastapi import FastAPI

from app.api import health


def create_app() -> FastAPI:
    app = FastAPI(title="OfficeCrew API")
    app.include_router(health.router)
    return app


app = create_app()
