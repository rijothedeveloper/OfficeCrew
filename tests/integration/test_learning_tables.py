"""Website import drafts, approved examples, knowledge gaps and copilot suggestions (doc 02)."""

from typing import Any
from uuid import UUID

import psycopg
import pytest
from psycopg import errors

from tests.integration.factory import Factory, rejected


def unit_vector(position: int) -> str:
    return "[" + ",".join("1" if i == position else "0" for i in range(768)) + "]"


def knowledge_draft(make: Factory, shop: UUID, **values: Any) -> UUID:
    site = "https://valleyair.example"
    defaults = {
        "shop_id": shop,
        "knowledge_import_id": make.insert("knowledge_import", shop_id=shop, site_url=site),
        "source_url": f"{site}/hours",
        "fetched_at": "2026-12-10T18:00:00Z",
        "proposed_kind": "fact",
        "content": {"topic": "hours", "text": "Open Monday to Friday, 8 am to 5 pm."},
    }
    return make.insert("knowledge_draft", **defaults | values)


def approved_example(make: Factory, shop: UUID, **values: Any) -> UUID:
    conversation = make.conversation(shop, make.customer(shop))
    reply = make.message(
        shop,
        conversation,
        direction="outbound",
        sender="staff",
        staff_user_id=make.staff_user(shop),
        body="Hi Maya, your tune-up is $89 and we can come Tuesday.",
    )
    defaults = {
        "shop_id": shop,
        "source_message_id": reply,
        "topic": "prices",
        "channel": "sms",
        "language": "en",
    }
    return make.insert("approved_example", **defaults | values)


# --- Website import ---


def test_a_reviewed_draft_names_its_reviewer(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    review = {"reviewer_id": owner, "reviewed_at": "2026-12-10T19:00:00Z"}
    knowledge_draft(make, shop)  # waiting for review
    knowledge_draft(make, shop, state="approved", **review)

    with rejected(conn, errors.CheckViolation):
        knowledge_draft(make, shop, state="approved")  # approved by nobody
    with rejected(conn, errors.CheckViolation):
        knowledge_draft(make, shop, state="draft", **review)  # reviewed but still a draft
    with rejected(conn, errors.CheckViolation):
        knowledge_draft(make, shop, proposed_kind="rumour")


def test_a_knowledge_draft_cannot_reach_a_reply(conn: psycopg.Connection) -> None:
    # Doc 02: "No foreign key from knowledge_draft to replies or turns", so a draft can
    # never be used before approval. Checked in both directions.
    points_at = {
        row[0]
        for row in conn.execute(
            "SELECT confrelid::regclass::text FROM pg_constraint"
            " WHERE contype = 'f' AND conrelid = 'knowledge_draft'::regclass"
        )
    }
    pointed_at_by = {
        row[0]
        for row in conn.execute(
            "SELECT conrelid::regclass::text FROM pg_constraint"
            " WHERE contype = 'f' AND confrelid = 'knowledge_draft'::regclass"
        )
    }
    assert points_at == {"shop", "knowledge_import", "staff_user"}
    # Only what an approved draft becomes may say where it came from.
    assert pointed_at_by == {"knowledge_item", "bookable_service"}


def test_an_approved_item_records_the_draft_it_came_from(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    draft = knowledge_draft(
        make, shop, state="approved", reviewer_id=owner, reviewed_at="2026-12-10T19:00:00Z"
    )
    item = make.knowledge_item(shop, owner, source_draft_id=draft)

    row = conn.execute(
        "SELECT source_draft_id FROM knowledge_item WHERE id = %s", [item]
    ).fetchone()
    assert row == (draft,)


# --- Approved examples ---


def test_a_new_example_is_a_candidate_that_expires_in_180_days(
    conn: psycopg.Connection, make: Factory
) -> None:
    example = approved_example(make, make.shop())

    row = conn.execute(
        "SELECT state, (expires_at - created_at) = interval '180 days'"
        " FROM approved_example WHERE id = %s",
        [example],
    ).fetchone()
    assert row == ("candidate", True)


def test_an_example_is_active_only_once_redacted(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    approved_example(
        make, shop, state="active", redacted_text="Hi {name}, your tune-up is {price}."
    )

    with rejected(conn, errors.CheckViolation):
        approved_example(make, shop, state="active")


def test_a_reply_becomes_at_most_one_example(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    example = approved_example(make, shop)
    reply = conn.execute(
        "SELECT source_message_id FROM approved_example WHERE id = %s", [example]
    ).fetchone()
    assert reply is not None

    with rejected(conn, errors.UniqueViolation):
        approved_example(make, shop, source_message_id=reply[0])


def test_examples_that_depend_on_a_fact_can_be_found(
    conn: psycopg.Connection, make: Factory
) -> None:
    # This is the lookup the retirement trigger (a later item) will use: when a fact
    # changes, find every example that relied on one of its versions.
    shop = make.shop()
    owner = make.staff_user(shop)
    price = make.knowledge_item(shop, owner, item_key="tune-up-price", topic="prices")
    hours = make.knowledge_item(shop, owner, item_key="hours")
    uses_price = approved_example(make, shop, depends_on_ids=[price])
    approved_example(make, shop, depends_on_ids=[hours])

    found = conn.execute(
        "SELECT id FROM approved_example WHERE shop_id = %s AND depends_on_ids && %s",
        [shop, [price]],
    ).fetchall()
    assert found == [(uses_price,)]


def test_an_embedding_belongs_to_one_item_or_one_example(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    item = make.knowledge_item(shop, make.staff_user(shop))
    example = approved_example(make, shop)
    row = {"shop_id": shop, "model": "gemini-embedding-2", "vector": unit_vector(0)}
    make.insert("embedding", knowledge_item_id=item, **row)
    make.insert("embedding", approved_example_id=example, **row)

    with rejected(conn, errors.CheckViolation):
        make.insert("embedding", **row)
    with rejected(conn, errors.CheckViolation):
        make.insert("embedding", knowledge_item_id=item, approved_example_id=example, **row)


# --- Knowledge gaps and the copilot ---


def test_a_gap_is_resolved_only_by_an_approved_fact(
    conn: psycopg.Connection, make: Factory
) -> None:
    # BR45: the assistant never adds to its own knowledge; the owner closes a gap.
    shop = make.shop()
    gap = {"shop_id": shop, "week_start": "2026-12-07", "question_count": 6}
    fact = make.knowledge_item(shop, make.staff_user(shop), item_key="financing")
    make.insert("knowledge_gap", topic_label="financing", **gap)
    make.insert(
        "knowledge_gap", topic_label="heat pumps", state="resolved", resolving_item_id=fact, **gap
    )

    with rejected(conn, errors.CheckViolation):
        make.insert("knowledge_gap", topic_label="rebates", state="resolved", **gap)
    with rejected(conn, errors.UniqueViolation):
        make.insert("knowledge_gap", topic_label="financing", **gap)


@pytest.mark.parametrize("kind", ["summary", "reply", "next_step", "dictation"])
def test_copilot_suggestion_kinds(conn: psycopg.Connection, make: Factory, kind: str) -> None:
    shop = make.shop()
    conversation = make.conversation(shop, make.customer(shop))
    make.insert(
        "copilot_suggestion", shop_id=shop, conversation_id=conversation, kind=kind, text="..."
    )


def test_an_unknown_copilot_suggestion_kind_is_refused(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    conversation = make.conversation(shop, make.customer(shop))

    with rejected(conn, errors.CheckViolation):
        make.insert(
            "copilot_suggestion", shop_id=shop, conversation_id=conversation, kind="joke", text="."
        )
