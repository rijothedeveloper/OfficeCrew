"""Chat sessions, forms, calls, estimate follow-up, outcomes and the daily brief (doc 02)."""

from datetime import UTC, datetime, timedelta
from typing import Any

import psycopg
import pytest
from psycopg import errors

from tests.integration.factory import Factory, rejected

IN_30_DAYS = datetime.now(UTC) + timedelta(days=30)


# --- Web chat, forms and calls ---


def test_a_chat_token_identifies_one_session(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    session = {
        "shop_id": shop,
        "conversation_id": make.conversation(shop, make.customer(shop), current_channel="web_chat"),
        "browser_token_hash": "sha256:abc",
        "bot_check_result": "passed",
    }
    make.insert("chat_session", **session)

    with rejected(conn, errors.UniqueViolation):
        make.insert("chat_session", **session)


def test_a_spam_form_submission_needs_no_conversation(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    spam = make.insert("form_submission", shop_id=shop, fields={"msg": "buy now"}, spam_score=0.98)

    row = conn.execute(
        "SELECT conversation_id FROM form_submission WHERE id = %s", [spam]
    ).fetchone()
    assert row == (None,)


def test_consent_wording_is_stored_with_its_version(
    conn: psycopg.Connection, make: Factory
) -> None:
    # BR18: the exact checkbox text and its version are kept with each submission.
    shop = make.shop()
    wording = "Text me about my request. Msg frequency varies. Reply STOP to opt out."
    make.insert(
        "form_submission", shop_id=shop, consent_wording=wording, consent_wording_version="2026-12"
    )

    with rejected(conn, errors.CheckViolation):
        make.insert("form_submission", shop_id=shop, consent_wording=wording)


def test_a_call_is_one_row_however_many_legs_arrive(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    make.insert("call", shop_id=shop, original_call_id="CA100")
    make.insert("call", shop_id=make.shop(), original_call_id="CA100")  # another shop: fine

    with rejected(conn, errors.UniqueViolation):
        make.insert("call", shop_id=shop, original_call_id="CA100")
    with rejected(conn, errors.CheckViolation):
        make.insert("call", shop_id=shop, original_call_id="CA101", disposition="voicemail")


# --- Estimate follow-up ---


def test_a_new_decision_waits_for_review(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    decision = make.decision(shop, make.customer(shop))

    assert conn.execute("SELECT state FROM decision WHERE id = %s", [decision]).fetchone() == (
        "needs_review",
    )


def test_importing_the_same_estimate_twice_changes_nothing(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    customer = make.customer(shop)
    decision = make.decision(shop, customer, job_ref="EST-2041")
    make.estimate_revision(shop, decision, source_row_id="2041-a")

    with rejected(conn, errors.UniqueViolation):
        make.decision(shop, customer, job_ref="EST-2041")
    with rejected(conn, errors.UniqueViolation):
        make.estimate_revision(shop, decision, revision=2, source_row_id="2041-a")


@pytest.mark.parametrize(
    "values",
    [
        {"state": "held"},  # no hold reason
        {"state": "needs_review", "hold_reason": "Unclear match"},  # reason without the hold
        {"state": "deferred"},  # no date to come back
        {"state": "closed"},  # no outcome
        {"state": "awaiting_reply", "close_outcome": "declined"},  # outcome while still open
        {"state": "closed", "close_outcome": "ghosted"},  # not a listed outcome
        {"state": "paused"},  # not a listed state
    ],
)
def test_a_decision_state_carries_what_it_needs(
    conn: psycopg.Connection, make: Factory, values: dict[str, Any]
) -> None:
    shop = make.shop()
    with rejected(conn, errors.CheckViolation):
        make.decision(shop, make.customer(shop), **values)


def test_valid_decision_states_are_accepted(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    customer = make.customer(shop)
    make.decision(shop, customer, state="held", hold_reason="Expired terms")
    make.decision(shop, customer, state="deferred", deferred_until="2027-01-15T17:00:00Z")
    make.decision(shop, customer, state="closed", close_outcome="accepted")


def test_a_quote_link_token_is_unique_everywhere(conn: psycopg.Connection, make: Factory) -> None:
    def link(token_hash: str) -> None:
        shop = make.shop()
        customer = make.customer(shop)
        decision = make.decision(shop, customer)
        make.insert(
            "quote_link",
            shop_id=shop,
            decision_id=decision,
            estimate_revision_id=make.estimate_revision(shop, decision),
            contact_point_id=make.contact_point(shop, customer),
            token_hash=token_hash,
            expires_at=IN_30_DAYS,
        )

    link("sha256:one")
    # The token alone opens the page, so two shops must never share one.
    with rejected(conn, errors.UniqueViolation):
        link("sha256:one")


def test_a_draft_belongs_to_a_conversation_or_a_decision(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    customer = make.customer(shop)
    conversation = make.conversation(shop, customer)
    decision = make.decision(shop, customer)
    reminder = {"shop_id": shop, "channel": "sms", "language": "en", "content": "Any questions?"}
    make.insert("draft", decision_id=decision, **reminder)  # an estimate reminder

    with rejected(conn, errors.CheckViolation):
        make.insert("draft", **reminder)
    with rejected(conn, errors.CheckViolation):
        make.insert("draft", conversation_id=conversation, decision_id=decision, **reminder)


# --- Outcomes ---


def test_a_payment_read_twice_is_recorded_once(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    job = make.insert(
        "job_record", shop_id=shop, decision_id=make.decision(shop, make.customer(shop))
    )
    entry = {"shop_id": shop, "job_record_id": job, "type": "receipt", "amount_cents": 642000}
    make.insert("financial_entry", external_id="PAY-1", **entry)

    with rejected(conn, errors.UniqueViolation):
        make.insert("financial_entry", external_id="PAY-1", **entry)
    with rejected(conn, errors.CheckViolation):
        make.insert("financial_entry", external_id="PAY-2", **entry | {"amount_cents": -1})
    with rejected(conn, errors.CheckViolation):
        make.insert("financial_entry", external_id="PAY-3", **entry | {"type": "tip"})


# --- Daily brief ---


def test_a_person_has_one_live_brief_subscription_per_channel(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    first = make.insert("brief_subscription", shop_id=shop, staff_user_id=owner, channel="sms")
    make.insert("brief_subscription", shop_id=shop, staff_user_id=owner, channel="email")

    with rejected(conn, errors.UniqueViolation):
        make.insert("brief_subscription", shop_id=shop, staff_user_id=owner, channel="sms")

    # After opting out, opting in again is a new row; the old one stays as history.
    conn.execute("UPDATE brief_subscription SET opted_out_at = now() WHERE id = %s", [first])
    make.insert("brief_subscription", shop_id=shop, staff_user_id=owner, channel="sms")


def test_a_shop_gets_one_brief_per_day(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    brief = {
        "shop_id": shop,
        "brief_date": "2026-12-10",
        "metrics": {"chats": 12, "booked": 4},
        "text": "Valley Air, Thu: 12 chats, 4 booked. Nothing needs you today.",
    }
    make.insert("daily_brief", **brief)

    with rejected(conn, errors.UniqueViolation):
        make.insert("daily_brief", **brief)
