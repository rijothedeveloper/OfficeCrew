"""Database roles and row-level security (doc 02; CLAUDE.md rule 8).

The other integration tests run as a superuser, which row-level security does not apply
to. These tests switch to each role first, the way a service does, and check what it can
and cannot reach.
"""

from uuid import UUID

import psycopg
import pytest
from psycopg import errors

from tests.integration.factory import Factory, acting_as, rejected

INSERT_ONLY_TABLES = [
    "audit_event",
    "bookable_service",
    "consent",
    "estimate_revision",
    "financial_entry",
    "knowledge_item",
    "policy_version",
    "retirement",
    "style_profile",
    "system_template",
]


def names(conn: psycopg.Connection, shop_table: str = "customer") -> list[str]:
    rows = conn.execute(f"SELECT display_name FROM {shop_table} ORDER BY display_name")
    return [row[0] for row in rows]


def can(conn: psycopg.Connection, role: str, table: str, privilege: str) -> bool:
    row = conn.execute(
        "SELECT has_table_privilege(%s, %s, %s)", [role, table, privilege]
    ).fetchone()
    assert row is not None
    allowed: bool = row[0]
    return allowed


@pytest.fixture
def two_shops(make: Factory) -> tuple[UUID, UUID]:
    valley_air, comfort_pros = make.shop(name="Valley Air"), make.shop(name="Comfort Pros")
    make.customer(valley_air, display_name="Maya (Valley Air)")
    make.customer(comfort_pros, display_name="Luis (Comfort Pros)")
    return valley_air, comfort_pros


# --- app_tenant: everything inside one shop, nothing outside it ---


def test_a_tenant_sees_only_its_own_shops_rows(
    conn: psycopg.Connection, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, comfort_pros = two_shops

    # The same query, with no WHERE clause, returns different rows for each shop.
    with acting_as(conn, "app_tenant", valley_air):
        assert names(conn) == ["Maya (Valley Air)"]
    with acting_as(conn, "app_tenant", comfort_pros):
        assert names(conn) == ["Luis (Comfort Pros)"]


def test_with_no_shop_named_a_tenant_sees_nothing(
    conn: psycopg.Connection, two_shops: tuple[UUID, UUID]
) -> None:
    # Fail closed: forgetting to name the shop shows no rows, not every row.
    with acting_as(conn, "app_tenant"):
        assert names(conn) == []


def test_a_malformed_shop_id_is_an_error_not_an_open_door(
    conn: psycopg.Connection, two_shops: tuple[UUID, UUID]
) -> None:
    conn.execute("SET LOCAL ROLE app_tenant")
    conn.execute("SELECT set_config('app.shop_id', 'not-a-shop', true)")
    with rejected(conn, errors.InvalidTextRepresentation):
        conn.execute("SELECT 1 FROM customer")
    conn.execute("RESET ROLE")


def test_a_tenant_cannot_write_a_row_for_another_shop(
    conn: psycopg.Connection, make: Factory, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, comfort_pros = two_shops

    with acting_as(conn, "app_tenant", valley_air):
        make.customer(valley_air, display_name="New at Valley Air")
        with rejected(conn, errors.InsufficientPrivilege):
            make.customer(comfort_pros, display_name="Planted in Comfort Pros")
        # Nor move one of its own rows into the other shop.
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("UPDATE customer SET shop_id = %s", [comfort_pros])


def test_a_tenant_cannot_change_another_shops_rows(
    conn: psycopg.Connection, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, comfort_pros = two_shops

    with acting_as(conn, "app_tenant", valley_air):
        # No WHERE clause, yet only Valley Air's own row is touched.
        changed = conn.execute("UPDATE customer SET display_name = 'renamed'").rowcount
    assert changed == 1
    with acting_as(conn, "app_tenant", comfort_pros):
        assert names(conn) == ["Luis (Comfort Pros)"]


def test_a_tenant_sees_its_own_shop_and_cannot_create_one(
    conn: psycopg.Connection, make: Factory, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, _ = two_shops

    with acting_as(conn, "app_tenant", valley_air):
        assert [row[0] for row in conn.execute("SELECT name FROM shop")] == ["Valley Air"]
        with rejected(conn, errors.InsufficientPrivilege):
            make.shop(name="A shop of my own")


def test_the_current_version_views_follow_the_same_rules(
    conn: psycopg.Connection, make: Factory, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, comfort_pros = two_shops
    make.knowledge_item(valley_air, make.staff_user(valley_air), item_key="hours")
    make.knowledge_item(comfort_pros, make.staff_user(comfort_pros), item_key="financing")

    with acting_as(conn, "app_tenant", valley_air):
        keys = [row[0] for row in conn.execute("SELECT item_key FROM current_knowledge_item")]
    assert keys == ["hours"]


# --- Insert-only history ---


@pytest.mark.parametrize("table", INSERT_ONLY_TABLES)
def test_history_tables_can_be_added_to_but_not_rewritten(
    conn: psycopg.Connection, table: str
) -> None:
    assert can(conn, "app_tenant", table, "INSERT")
    assert can(conn, "app_tenant", table, "SELECT")
    assert not can(conn, "app_tenant", table, "UPDATE")
    assert not can(conn, "app_tenant", table, "DELETE")


def test_a_consent_cannot_be_edited_or_removed(
    conn: psycopg.Connection, make: Factory, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, _ = two_shops
    phone = make.contact_point(valley_air, make.customer(valley_air))

    with acting_as(conn, "app_tenant", valley_air):
        make.consent(valley_air, phone)
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("UPDATE consent SET purpose = 'sms_marketing'")
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("DELETE FROM consent")


def test_a_tenant_can_delete_only_embeddings(conn: psycopg.Connection) -> None:
    deletable = {
        row[0]
        for row in conn.execute(
            "SELECT relname FROM pg_class"
            " WHERE relnamespace = 'public'::regnamespace AND relkind = 'r'"
            " AND has_table_privilege('app_tenant', oid, 'DELETE')"
        )
    }
    assert deletable == {"embedding"}


# --- ingest_writer: route, store, enqueue ---


def test_ingest_can_route_store_and_enqueue_but_not_read_tenant_data(
    conn: psycopg.Connection, make: Factory, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, _ = two_shops
    make.insert(
        "channel_endpoint",
        shop_id=valley_air,
        channel="sms",
        provider="twilio",
        address="+15595550100",
    )
    store = (
        "INSERT INTO inbound_event (shop_id, source, external_id, payload)"
        " VALUES (%s, 'twilio_sms', 'SM1', '{}') ON CONFLICT (source, external_id) DO NOTHING"
        " RETURNING id"
    )

    with acting_as(conn, "ingest_writer"):
        # Which shop does this number belong to? Asked without naming a shop.
        shop = conn.execute(
            "SELECT shop_id FROM channel_endpoint WHERE provider = 'twilio' AND address = %s",
            ["+15595550100"],
        ).fetchone()
        assert shop == (valley_air,)

        first = conn.execute(store, [valley_air]).fetchone()
        replay = conn.execute(store, [valley_air]).fetchone()
        assert first is not None
        assert replay is None  # the provider sent it twice; nothing new was stored
        conn.execute(
            "INSERT INTO job (shop_id, kind, payload) VALUES (%s, 'normalize', %s)",
            [valley_air, psycopg.types.json.Jsonb({"inbound_event_id": str(first[0])})],
        )

        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT payload FROM inbound_event")
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT display_name FROM customer")
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT kind FROM job")


# --- queue_runner: claim jobs, nothing else ---


def test_the_queue_runner_claims_jobs_of_any_shop_and_reads_nothing_else(
    conn: psycopg.Connection, make: Factory, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, comfort_pros = two_shops
    make.insert("job", shop_id=valley_air, kind="rls-test")
    make.insert("job", shop_id=comfort_pros, kind="rls-test")
    make.insert("job", kind="rls-test")  # belongs to no shop

    with acting_as(conn, "queue_runner"):
        claimed = conn.execute(
            "UPDATE job SET state = 'running', claimed_at = now(), attempts = attempts + 1"
            " WHERE kind = 'rls-test' AND state = 'queued'"
        ).rowcount
        assert claimed == 3
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT body FROM message")

    # A shop's own handler sees only that shop's job.
    with acting_as(conn, "app_tenant", valley_air):
        mine = conn.execute("SELECT count(*) FROM job WHERE kind = 'rls-test'").fetchone()
    assert mine == (1,)


# --- operator_ro: health across shops, no content ---


def test_the_operator_sees_quarantined_events_without_their_payload(
    conn: psycopg.Connection, make: Factory
) -> None:
    make.insert(
        "inbound_event",
        source="twilio_sms",
        external_id="Q1",
        status="quarantined",
        quarantine_reason="no_endpoint",
        payload={"text": "hello?"},
    )

    with acting_as(conn, "operator_ro"):
        reasons = conn.execute(
            "SELECT quarantine_reason FROM inbound_event WHERE status = 'quarantined'"
        ).fetchall()
        assert reasons == [("no_endpoint",)]
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT payload FROM inbound_event")
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT display_name FROM customer")

    # No shop's staff can see an event that was never routed to a shop.
    with acting_as(conn, "app_tenant"):
        visible = conn.execute("SELECT count(*) FROM inbound_event").fetchone()
    assert visible == (0,)


# --- retention: remove content without being able to read it ---


def test_retention_can_blank_message_text_it_cannot_read(
    conn: psycopg.Connection, make: Factory, two_shops: tuple[UUID, UUID]
) -> None:
    valley_air, _ = two_shops
    conversation = make.conversation(valley_air, make.customer(valley_air))
    old = make.message(valley_air, conversation, occurred_at="2020-01-01T00:00:00Z")
    recent = make.message(valley_air, conversation)

    with acting_as(conn, "retention"):
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT body FROM message")
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT display_name FROM customer")
        removed = conn.execute(
            "UPDATE message SET body = NULL WHERE occurred_at < now() - interval '24 months'"
        ).rowcount
        assert removed == 1

    bodies: dict[UUID, bool] = dict(
        conn.execute("SELECT id, body IS NULL FROM message WHERE id = ANY (%s)", [[old, recent]])
    )
    # The old text is gone, the row stays, and the recent message is untouched.
    assert bodies == {old: True, recent: False}


# --- migrator: structure only ---


def test_the_migrator_role_has_no_access_to_data(
    conn: psycopg.Connection, two_shops: tuple[UUID, UUID]
) -> None:
    with acting_as(conn, "migrator"):
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT display_name FROM customer")
        with rejected(conn, errors.InsufficientPrivilege):
            conn.execute("SELECT kind FROM job")
