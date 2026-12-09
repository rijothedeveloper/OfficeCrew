"""Health check shared by the `api` and `worker` services."""

from typing import Literal

from fastapi import APIRouter
from pydantic import BaseModel

router = APIRouter()


class Health(BaseModel):
    status: Literal["ok"] = "ok"


@router.get("/healthz")
def healthz() -> Health:
    """Say the process is up and serving.

    It checks no dependency on purpose: a platform that restarts instances on a failed
    health check must not restart every instance because the database is briefly away.
    """
    return Health()
