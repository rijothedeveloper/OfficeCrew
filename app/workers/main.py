"""The `worker` service: `uvicorn app.workers.main:app`.

Cloud Run runs the worker as a service, so it must listen on a port and answer a health
check even though its real work is the queue loops (doc 03). Those loops start with the
job queue in Milestone 2; until then this serves the health check only.
"""

from fastapi import FastAPI

from app.api import health


def create_app() -> FastAPI:
    # Not an API for clients: no schema or docs pages.
    app = FastAPI(title="OfficeCrew worker", openapi_url=None, docs_url=None, redoc_url=None)
    app.include_router(health.router)
    return app


app = create_app()
