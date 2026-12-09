# OfficeCrew local commands. Needs Docker, uv and dbmate on the PATH.
#
#   make dev       start Postgres, apply migrations, then run the api and worker with reload
#   make migrate   apply migrations to the dev database
#   make test      rebuild the test database from the migrations, then run every test
#   make db        start Postgres only
#   make api       run the api only        make worker   run the worker only
#
# Set OFFICECREW_DB_PORT in the environment if 5432 is taken, for example
# `OFFICECREW_DB_PORT=5434 make test`. docker-compose.yml reads the same variable.
# API_PORT and WORKER_PORT move the two services the same way.

OFFICECREW_DB_PORT ?= 5432
API_PORT ?= 8000
WORKER_PORT ?= 8001
DB_SERVER := postgres://officecrew:officecrew@127.0.0.1:$(OFFICECREW_DB_PORT)

# The dev database keeps its data between runs. The test database is dropped and rebuilt
# by every `make test`, so nothing in it is worth keeping.
DATABASE_URL ?= $(DB_SERVER)/officecrew?sslmode=disable
TEST_DATABASE_URL ?= $(DB_SERVER)/officecrew_test?sslmode=disable

export OFFICECREW_DB_PORT
export DATABASE_URL

# dbmate would write db/schema.sql with pg_dump after each migration. That needs a pg_dump
# matching the server on the host and leaves out grants, so the migrations stay the only
# description of the schema (PLAN.md decisions log).
export DBMATE_NO_DUMP_SCHEMA := true
# Refuse a migration older than one already applied instead of slotting it in.
export DBMATE_STRICT := true

.PHONY: dev api worker migrate test db

# Runs both services side by side until Ctrl-C. `web` joins with its own Milestone 0 item.
dev: migrate
	$(MAKE) -j2 api worker

api:
	uv run uvicorn app.api.main:app --reload --reload-dir app --host 127.0.0.1 --port $(API_PORT)

worker:
	uv run uvicorn app.workers.main:app --reload --reload-dir app --host 127.0.0.1 --port $(WORKER_PORT)

migrate: db
	dbmate up

test: db
	dbmate --url "$(TEST_DATABASE_URL)" drop
	dbmate --url "$(TEST_DATABASE_URL)" up
	DATABASE_URL="$(TEST_DATABASE_URL)" uv run pytest

db:
	docker compose up -d --wait
