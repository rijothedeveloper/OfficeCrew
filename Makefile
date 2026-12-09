# OfficeCrew local commands. Needs Docker, uv and dbmate on the PATH.
#
#   make dev       start Postgres and apply migrations to the dev database
#   make migrate   apply migrations to the dev database
#   make test      rebuild the test database from the migrations, then run every test
#   make db        start Postgres only
#
# Set OFFICECREW_DB_PORT in the environment if 5432 is taken, for example
# `OFFICECREW_DB_PORT=5434 make test`. docker-compose.yml reads the same variable.

OFFICECREW_DB_PORT ?= 5432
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

.PHONY: dev migrate test db

# The api, worker and web processes join this target with their own Milestone 0 items.
dev: migrate
	@echo "Postgres is on 127.0.0.1:$(OFFICECREW_DB_PORT), database officecrew, migrations applied."

migrate: db
	dbmate up

test: db
	dbmate --url "$(TEST_DATABASE_URL)" drop
	dbmate --url "$(TEST_DATABASE_URL)" up
	DATABASE_URL="$(TEST_DATABASE_URL)" uv run pytest

db:
	docker compose up -d --wait
