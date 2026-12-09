# OfficeCrew local commands. Needs Docker, uv, dbmate and Node.js (with npm) on the PATH.
#
#   make dev       start Postgres, apply migrations, then run api, worker and web with reload
#   make migrate   apply migrations to the dev database
#   make test      rebuild the test database from the migrations, then run the Python and web tests
#   make lint      lint and type-check Python and web
#   make client    regenerate web's API schema and TypeScript types after an API change
#   make db        start Postgres only
#   make api       run one service only; also `make worker` and `make web`
#
# Set OFFICECREW_DB_PORT in the environment if 5432 is taken, for example
# `OFFICECREW_DB_PORT=5434 make test`. docker-compose.yml reads the same variable.
# API_PORT, WORKER_PORT and WEB_PORT move the three services the same way.

OFFICECREW_DB_PORT ?= 5432
API_PORT ?= 8000
WORKER_PORT ?= 8001
WEB_PORT ?= 3000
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
# Next.js sends anonymous usage data to Vercel unless this is set.
export NEXT_TELEMETRY_DISABLED := 1

# npm writes this file on every install, so it is older than package-lock.json exactly
# when the installed packages are out of date.
WEB_DEPS := web/node_modules/.package-lock.json

.PHONY: dev api worker web migrate test lint client db

# Runs the three services side by side until Ctrl-C.
dev: migrate $(WEB_DEPS)
	$(MAKE) -j3 api worker web

api:
	uv run uvicorn app.api.main:app --reload --reload-dir app --host 127.0.0.1 --port $(API_PORT)

worker:
	uv run uvicorn app.workers.main:app --reload --reload-dir app --host 127.0.0.1 --port $(WORKER_PORT)

web: $(WEB_DEPS)
	cd web && API_URL=http://127.0.0.1:$(API_PORT) npm run dev -- --port $(WEB_PORT)

migrate: db
	dbmate up

test: db $(WEB_DEPS)
	dbmate --url "$(TEST_DATABASE_URL)" drop
	dbmate --url "$(TEST_DATABASE_URL)" up
	DATABASE_URL="$(TEST_DATABASE_URL)" uv run pytest
	cd web && npm test

lint: $(WEB_DEPS)
	uv run ruff check .
	uv run ruff format --check .
	uv run mypy
	cd web && npm run lint && npm run typecheck

# The schema comes straight from the FastAPI app, so the api does not have to be running.
client: $(WEB_DEPS)
	uv run python -m app.api.openapi > web/lib/api/openapi.json
	cd web && npm run generate:api

$(WEB_DEPS): web/package-lock.json
	cd web && npm ci --no-audit --no-fund
	touch $@

db:
	docker compose up -d --wait
