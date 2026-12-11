"""Builds rows for integration tests, filling in the columns a test doesn't care about."""

from collections.abc import Iterator
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta
from typing import Any
from uuid import UUID

import psycopg
import pytest
from psycopg import sql
from psycopg.types.json import Jsonb


@contextmanager
def rejected(conn: psycopg.Connection, error: type[psycopg.Error]) -> Iterator[None]:
    """Expect the database to refuse what happens inside, with `error`.

    The inner transaction is a savepoint: Postgres aborts a transaction on any error, and
    rolling back to the savepoint lets the test carry on with the same connection.
    """
    with pytest.raises(error), conn.transaction():
        yield


@contextmanager
def acting_as(conn: psycopg.Connection, role: str, shop: UUID | None = None) -> Iterator[None]:
    """Run what happens inside as a database role, optionally working for one shop.

    The test connection signs in as a superuser, which skips row-level security. This
    does what a service does at the start of each transaction: switch to the role, and
    name the shop.
    """
    conn.execute(sql.SQL("SET LOCAL ROLE {}").format(sql.Identifier(role)))
    conn.execute("SELECT set_config('app.shop_id', %s, true)", [str(shop) if shop else ""])
    try:
        yield
    finally:
        conn.execute("RESET ROLE")
        conn.execute("SELECT set_config('app.shop_id', '', true)")


class Factory:
    def __init__(self, conn: psycopg.Connection) -> None:
        self.conn = conn
        self._counter = 0

    def _next(self) -> int:
        self._counter += 1
        return self._counter

    def insert(self, table: str, **values: Any) -> UUID:
        """Insert one row and return its id. A dict value is sent as jsonb."""
        adapted = [Jsonb(v) if isinstance(v, dict) else v for v in values.values()]
        query = sql.SQL("INSERT INTO {} ({}) VALUES ({}) RETURNING id").format(
            sql.Identifier(table),
            sql.SQL(", ").join(sql.Identifier(column) for column in values),
            sql.SQL(", ").join(sql.Placeholder() for _ in values),
        )
        row = self.conn.execute(query, adapted).fetchone()
        assert row is not None
        new_id: UUID = row[0]
        return new_id

    def shop(self, **values: Any) -> UUID:
        defaults = {"name": f"Shop {self._next()}", "timezone": "America/Los_Angeles"}
        return self.insert("shop", **defaults | values)

    def staff_user(self, shop: UUID, **values: Any) -> UUID:
        n = self._next()
        defaults = {"shop_id": shop, "name": f"Staff {n}", "email": f"staff{n}@example.com"}
        return self.insert("staff_user", **defaults | values)

    def customer(self, shop: UUID, **values: Any) -> UUID:
        return self.insert("customer", **{"shop_id": shop} | values)

    def contact_point(self, shop: UUID, customer: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "customer_id": customer,
            "kind": "phone",
            "value": f"+1559555{self._next():04d}",
        }
        return self.insert("contact_point", **defaults | values)

    def conversation(self, shop: UUID, customer: UUID, **values: Any) -> UUID:
        defaults = {"shop_id": shop, "customer_id": customer, "current_channel": "sms"}
        return self.insert("conversation", **defaults | values)

    def message(self, shop: UUID, conversation: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "conversation_id": conversation,
            "channel": "sms",
            "direction": "inbound",
            "sender": "customer",
            "body": "Is my AC tune-up still on for Tuesday?",
        }
        return self.insert("message", **defaults | values)

    def draft(self, shop: UUID, conversation: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "conversation_id": conversation,
            "channel": "sms",
            "language": "en",
            "content": "Yes, Tuesday between 1 and 3 pm.",
        }
        return self.insert("draft", **defaults | values)

    def action_proposal(self, shop: UUID, conversation: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "conversation_id": conversation,
            "kind": "callback",
            "payload": {"when": "tomorrow morning"},
        }
        return self.insert("action_proposal", **defaults | values)

    def approval(self, shop: UUID, approver: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "approver_id": approver,
            "bound_facts_hash": "sha256:test",
            "expires_at": datetime.now(UTC) + timedelta(hours=24),
        }
        return self.insert("approval", **defaults | values)

    def action(self, shop: UUID, **values: Any) -> UUID:
        defaults = {"shop_id": shop, "kind": "send", "idempotency_key": f"key-{self._next()}"}
        return self.insert("action", **defaults | values)

    def consent(self, shop: UUID, contact_point: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "contact_point_id": contact_point,
            "purpose": "sms_service",
            "channel": "sms",
            "kind": "grant",
            "source": "form",
            "wording_version": "2026-12",
        }
        return self.insert("consent", **defaults | values)

    def restriction(self, shop: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "scope": "all",
            "channel": "sms",
            "reason": "Customer replied STOP",
            "detected_by": "rules",
        }
        return self.insert("restriction", **defaults | values)

    def knowledge_item(self, shop: UUID, reviewer: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "item_key": f"fact-{self._next()}",
            "version": 1,
            "topic": "hours",
            "text": "Open Monday to Friday, 8 am to 5 pm.",
            "reviewer_id": reviewer,
        }
        return self.insert("knowledge_item", **defaults | values)

    def bookable_service(self, shop: UUID, reviewer: UUID, **values: Any) -> UUID:
        defaults = {
            "shop_id": shop,
            "service_key": f"service-{self._next()}",
            "version": 1,
            "name": "AC tune-up",
            "price_cents": 8900,
            "duration_minutes": 60,
            "reviewer_id": reviewer,
        }
        return self.insert("bookable_service", **defaults | values)

    def decision(self, shop: UUID, customer: UUID, **values: Any) -> UUID:
        defaults = {"shop_id": shop, "customer_id": customer, "job_ref": f"EST-{self._next()}"}
        return self.insert("decision", **defaults | values)

    def estimate_revision(self, shop: UUID, decision: UUID, **values: Any) -> UUID:
        n = self._next()
        defaults = {
            "shop_id": shop,
            "decision_id": decision,
            "revision": 1,
            "source_row_id": f"row-{n}",
            "amount_cents": 642000,
        }
        return self.insert("estimate_revision", **defaults | values)
