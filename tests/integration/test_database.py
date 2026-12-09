"""The local database matches what the specs and Cloud SQL expect (PLAN.md Milestone 0)."""

from pathlib import Path

import psycopg

MIGRATIONS_DIR = Path(__file__).resolve().parents[2] / "db" / "migrations"


def scalar(conn: psycopg.Connection, query: str) -> object:
    row = conn.execute(query).fetchone()
    assert row is not None
    return row[0]


def test_server_is_postgres_16(conn: psycopg.Connection) -> None:
    assert conn.info.server_version // 10000 == 16


def test_server_timezone_is_utc(conn: psycopg.Connection) -> None:
    # Times are UTC instants, shown in the shop's timezone by the app (doc 02).
    assert scalar(conn, "SHOW timezone") in {"UTC", "Etc/UTC"}


def test_every_migration_file_is_applied(conn: psycopg.Connection) -> None:
    on_disk = {path.name.split("_", 1)[0] for path in MIGRATIONS_DIR.glob("*.sql")}
    applied = {row[0] for row in conn.execute("SELECT version FROM schema_migrations")}
    assert on_disk, "no migration files found"
    assert applied == on_disk


def test_pgvector_is_enabled_at_the_cloud_sql_version(conn: psycopg.Connection) -> None:
    # 0.8.5 is what Cloud SQL offers for PostgreSQL 16 (PLAN.md decisions log). A newer
    # local version could accept SQL that staging rejects.
    version = scalar(conn, "SELECT extversion FROM pg_extension WHERE extname = 'vector'")
    assert version == "0.8.5"


def test_nearest_neighbour_search_works(conn: psycopg.Connection) -> None:
    conn.execute("CREATE TEMP TABLE item (id int, embedding vector(3))")
    conn.execute("INSERT INTO item VALUES (1, '[1,0,0]'), (2, '[0,1,0]')")
    conn.execute("CREATE INDEX ON item USING hnsw (embedding vector_cosine_ops)")
    nearest = scalar(conn, "SELECT id FROM item ORDER BY embedding <=> '[0.9,0.1,0]' LIMIT 1")
    assert nearest == 1
