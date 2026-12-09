"""Fixtures for tests that need a real Postgres (CLAUDE.md conventions).

`make test` rebuilds the test database from the migrations and passes its URL in
DATABASE_URL. These tests fail, never skip, when no database is configured: a skipped
integration test would look like a pass.
"""

import os
from collections.abc import Iterator
from urllib.parse import urlsplit

import psycopg
import pytest

from tests.integration.factory import Factory


@pytest.fixture(scope="session")
def database_url() -> str:
    url = os.environ.get("DATABASE_URL")
    if not url:
        pytest.fail("Integration tests need DATABASE_URL. Run `make test`.", pytrace=False)
    database = urlsplit(url).path.lstrip("/")
    # Tests write and delete freely, so they must never be pointed at the dev database.
    if not database.endswith("_test"):
        pytest.fail(
            f"Integration tests only run against a database named *_test, not {database!r}. "
            "Run `make test`.",
            pytrace=False,
        )
    return url


@pytest.fixture
def conn(database_url: str) -> Iterator[psycopg.Connection]:
    """One connection per test; whatever the test wrote is rolled back afterwards."""
    with psycopg.connect(database_url) as connection:
        yield connection
        connection.rollback()


@pytest.fixture
def make(conn: psycopg.Connection) -> Factory:
    """Builds test rows on the test's connection, so they are rolled back with it."""
    return Factory(conn)
