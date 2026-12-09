"""The core tables enforce the rules of doc 02 in the database itself (PLAN.md Milestone 1).

Each test states one rule and shows the database refusing a row that breaks it. Rules
that live here hold whatever the application code does.
"""

import psycopg
import pytest
from psycopg import errors

from tests.integration.factory import Factory, rejected

CORE_TABLES = {
    "shop",
    "staff_user",
    "channel_config",
    "channel_endpoint",
    "customer",
    "contact_point",
    "site",
    "consent",
    "restriction",
    "conversation",
    "message",
    "turn",
    "tool_call",
    "draft",
    "approval",
    "action_proposal",
    "action",
    "task",
    "policy_version",
    "system_template",
    "audit_event",
}

# Tables that are not owned by one shop. `shop` is the tenant itself.
NOT_TENANT_TABLES = {"shop", "schema_migrations"}


def column(conn: psycopg.Connection, query: str) -> set[str]:
    return {row[0] for row in conn.execute(query)}


# --- Structure: checked for every table, so a table added later can't skip the rules ---


def test_core_tables_exist(conn: psycopg.Connection) -> None:
    tables = column(conn, "SELECT tablename FROM pg_tables WHERE schemaname = 'public'")
    assert tables >= CORE_TABLES


def test_every_tenant_table_has_a_required_shop_id(conn: psycopg.Connection) -> None:
    tables = column(conn, "SELECT tablename FROM pg_tables WHERE schemaname = 'public'")
    with_shop_id = column(
        conn,
        """
        SELECT table_name FROM information_schema.columns
        WHERE table_schema = 'public' AND column_name = 'shop_id' AND is_nullable = 'NO'
        """,
    )
    assert tables - NOT_TENANT_TABLES - with_shop_id == set()


def test_every_tenant_table_can_be_referenced_together_with_its_shop(
    conn: psycopg.Connection,
) -> None:
    # `unique (shop_id, id)` is what a child table's two-column foreign key points at.
    tables = column(conn, "SELECT tablename FROM pg_tables WHERE schemaname = 'public'")
    with_key = column(
        conn,
        """
        SELECT c.conrelid::regclass::text
        FROM pg_constraint c
        WHERE c.contype = 'u'
          AND (SELECT array_agg(a.attname::text ORDER BY a.attname)
               FROM pg_attribute a
               WHERE a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)) = ARRAY['id', 'shop_id']
        """,
    )
    assert tables - NOT_TENANT_TABLES - with_key == set()


def test_every_foreign_key_stays_inside_one_shop(conn: psycopg.Connection) -> None:
    # Apart from the link to `shop` itself, every foreign key must carry shop_id, so a row
    # can only point at rows of its own shop.
    without_shop = column(
        conn,
        """
        SELECT c.conrelid::regclass::text || '.' || c.conname
        FROM pg_constraint c
        WHERE c.contype = 'f'
          AND c.connamespace = 'public'::regnamespace
          AND c.confrelid <> 'shop'::regclass
          AND NOT EXISTS (
              SELECT 1 FROM pg_attribute a
              WHERE a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
                AND a.attname = 'shop_id')
        """,
    )
    assert without_shop == set()


# --- Tenant isolation ---


def test_a_row_cannot_point_into_another_shop(conn: psycopg.Connection, make: Factory) -> None:
    valley_air, other_shop = make.shop(), make.shop()
    conversation = make.conversation(valley_air, make.customer(valley_air))

    with rejected(conn, errors.ForeignKeyViolation):
        make.message(other_shop, conversation)


def test_an_endpoint_address_belongs_to_one_shop_only(
    conn: psycopg.Connection, make: Factory
) -> None:
    # An incoming text is routed to a shop by the number it was sent to.
    endpoint = {"channel": "sms", "provider": "twilio", "address": "+15595550100"}
    make.insert("channel_endpoint", shop_id=make.shop(), **endpoint)

    with rejected(conn, errors.UniqueViolation):
        make.insert("channel_endpoint", shop_id=make.shop(), **endpoint)


# --- Safe defaults (BR01, BR04) ---


def test_a_new_shop_and_channel_start_unreleased_in_draft_mode(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    config = make.insert("channel_config", shop_id=shop, channel="sms")

    shop_status = conn.execute("SELECT status FROM shop WHERE id = %s", [shop]).fetchone()
    channel = conn.execute(
        "SELECT autonomy_level, released_at FROM channel_config WHERE id = %s", [config]
    ).fetchone()
    assert shop_status == ("not_released",)
    assert channel == ("draft", None)


# --- Value lists ---


@pytest.mark.parametrize(
    "values",
    [{"current_channel": "fax"}, {"state": "archived"}, {"language": "fr"}],
)
def test_a_value_outside_its_list_is_refused(
    conn: psycopg.Connection, make: Factory, values: dict[str, str]
) -> None:
    shop = make.shop()
    with rejected(conn, errors.CheckViolation):
        make.conversation(shop, make.customer(shop), **values)


def test_staff_roles_must_come_from_the_w01_list(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    make.staff_user(shop, roles=["owner", "approver"])

    with rejected(conn, errors.CheckViolation):
        make.staff_user(shop, roles=["owner", "janitor"])


def test_a_staff_email_is_unique_within_a_shop_ignoring_case(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    make.staff_user(shop, email="dana@valleyair.example")
    make.staff_user(make.shop(), email="dana@valleyair.example")  # another shop: fine

    with rejected(conn, errors.UniqueViolation):
        make.staff_user(shop, email="Dana@ValleyAir.example")


# --- Conversations and messages ---


def test_a_customer_has_one_conversation_per_shop(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    customer = make.customer(shop)
    make.conversation(shop, customer, state="closed")

    with rejected(conn, errors.UniqueViolation):
        make.conversation(shop, customer)


def test_a_replayed_provider_message_is_refused(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    conversation = make.conversation(shop, make.customer(shop))
    make.message(shop, conversation, provider_message_id="SM123")

    with rejected(conn, errors.UniqueViolation):
        make.message(shop, conversation, provider_message_id="SM123")

    # Messages without a provider id, such as web chat, are not treated as replays.
    make.message(shop, conversation, channel="web_chat")
    make.message(shop, conversation, channel="web_chat")


def test_an_inbound_message_is_always_from_the_customer(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    conversation = make.conversation(shop, make.customer(shop))

    with rejected(conn, errors.CheckViolation):
        make.message(shop, conversation, direction="inbound", sender="assistant")


# --- Consent and restrictions ---


def test_a_revoke_must_point_at_the_grant_it_withdraws(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    phone = make.contact_point(shop, make.customer(shop))
    grant = make.consent(shop, phone)
    make.consent(shop, phone, kind="revoke", revokes_id=grant)

    with rejected(conn, errors.CheckViolation):
        make.consent(shop, phone, kind="revoke")
    with rejected(conn, errors.CheckViolation):
        make.consent(shop, phone, kind="grant", revokes_id=grant)


def test_a_restriction_sits_on_a_contact_point_or_a_customer_never_both(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    customer = make.customer(shop)
    phone = make.contact_point(shop, customer)
    make.restriction(shop, contact_point_id=phone)
    make.restriction(shop, customer_id=customer, scope="sales", channel="all")

    with rejected(conn, errors.CheckViolation):
        make.restriction(shop)
    with rejected(conn, errors.CheckViolation):
        make.restriction(shop, contact_point_id=phone, customer_id=customer)


def test_only_a_model_raised_restriction_can_be_dismissed(
    conn: psycopg.Connection, make: Factory
) -> None:
    # BR56: dismissing a model-only flag is the one way a restriction ends without consent.
    shop = make.shop()
    phone = make.contact_point(shop, make.customer(shop))
    reviewer = make.staff_user(shop)
    dismissal = {
        "state": "dismissed",
        "dismissed_reason": "Customer was quoting a news story",
        "reviewed_by": reviewer,
    }
    make.restriction(shop, contact_point_id=phone, detected_by="model", **dismissal)

    with rejected(conn, errors.CheckViolation):
        make.restriction(shop, contact_point_id=phone, detected_by="rules", **dismissal)
    with rejected(conn, errors.CheckViolation):
        make.restriction(shop, contact_point_id=phone, detected_by="model", state="dismissed")


def test_a_restriction_is_released_only_by_a_new_consent(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    phone = make.contact_point(shop, make.customer(shop))
    consent = make.consent(shop, phone, source="sms")
    make.restriction(shop, contact_point_id=phone, state="released", released_by_consent_id=consent)

    with rejected(conn, errors.CheckViolation):
        make.restriction(shop, contact_point_id=phone, state="released")


# --- Approvals and actions (send once) ---


def test_an_approval_covers_exactly_one_draft_or_one_proposal(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    conversation = make.conversation(shop, make.customer(shop))
    approver = make.staff_user(shop)
    draft = make.draft(shop, conversation)
    proposal = make.action_proposal(shop, conversation)
    make.approval(shop, approver, draft_id=draft)
    make.approval(shop, approver, action_proposal_id=proposal)

    with rejected(conn, errors.CheckViolation):
        make.approval(shop, approver)
    with rejected(conn, errors.CheckViolation):
        make.approval(shop, approver, draft_id=draft, action_proposal_id=proposal)


def test_the_same_action_cannot_be_reserved_twice(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    make.action(shop, idempotency_key="reminder:decision-1:1")
    make.action(make.shop(), idempotency_key="reminder:decision-1:1")  # another shop: fine

    with rejected(conn, errors.UniqueViolation):
        make.action(shop, idempotency_key="reminder:decision-1:1")


def test_an_approval_starts_one_chain_of_actions(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    conversation = make.conversation(shop, make.customer(shop))
    proposal = make.action_proposal(shop, conversation, kind="booking", payload={"slot": "Tue 1-3"})
    approval = make.approval(shop, make.staff_user(shop), action_proposal_id=proposal)
    # A booking is the calendar write followed by the confirmation, under one approval.
    write = make.action(shop, kind="booking_write", approval_id=approval)
    make.action(shop, kind="send", approval_id=approval, previous_action_id=write)

    with rejected(conn, errors.UniqueViolation):
        make.action(shop, kind="booking_write", approval_id=approval)


def test_a_turn_writes_at_most_one_draft(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    conversation = make.conversation(shop, make.customer(shop))
    turn = make.insert("turn", shop_id=shop, conversation_id=conversation)
    make.draft(shop, conversation, turn_id=turn)

    with rejected(conn, errors.UniqueViolation):
        make.draft(shop, conversation, turn_id=turn)


# --- Tasks ---


def test_a_task_is_resolved_only_with_its_result(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    task = {
        "shop_id": shop,
        "type": "handoff",
        "question": "Can you match the quote from last spring?",
        "owner_id": make.staff_user(shop),
        "due_at": "2026-12-10T17:00:00Z",
        "original_due_at": "2026-12-10T17:00:00Z",
    }
    make.insert("task", **task)

    with rejected(conn, errors.CheckViolation):
        make.insert("task", **task, state="resolved")
