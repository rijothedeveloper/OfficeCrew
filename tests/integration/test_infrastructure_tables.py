"""inbound_event and job: the raw record of what arrives, and the work queue (doc 02, doc 03)."""

from uuid import UUID, uuid4

import psycopg
from psycopg import errors

from tests.integration.factory import Factory, rejected

# --- inbound_event ---


def test_a_new_event_is_stored_before_its_shop_is_known(
    conn: psycopg.Connection, make: Factory
) -> None:
    event = make.insert("inbound_event", source="twilio_sms", external_id="SM1", payload={"b": 1})

    row = conn.execute(
        "SELECT shop_id, status FROM inbound_event WHERE id = %s", [event]
    ).fetchone()
    assert row == (None, "new")


def test_a_replayed_event_is_refused(conn: psycopg.Connection, make: Factory) -> None:
    # Providers retry webhooks. The same event must never become two messages.
    make.insert("inbound_event", source="twilio_sms", external_id="SM1")
    make.insert("inbound_event", source="jobber", external_id="SM1")  # another source: fine

    with rejected(conn, errors.UniqueViolation):
        make.insert("inbound_event", source="twilio_sms", external_id="SM1")


def test_a_processed_event_belongs_to_a_shop(conn: psycopg.Connection, make: Factory) -> None:
    processed = {"source": "form", "status": "processed", "processed_at": "2026-12-09T18:00:00Z"}
    make.insert("inbound_event", external_id="F1", shop_id=make.shop(), **processed)

    with rejected(conn, errors.CheckViolation):
        make.insert("inbound_event", external_id="F2", **processed)


def test_a_quarantined_event_has_a_reason_and_no_shop(
    conn: psycopg.Connection, make: Factory
) -> None:
    # No shop keeps it out of every shop's view; only the operator sees it (doc 02).
    quarantined = {"source": "twilio_sms", "status": "quarantined"}
    make.insert("inbound_event", external_id="Q1", quarantine_reason="no_endpoint", **quarantined)

    with rejected(conn, errors.CheckViolation):
        make.insert("inbound_event", external_id="Q2", **quarantined)
    with rejected(conn, errors.CheckViolation):
        make.insert(
            "inbound_event",
            external_id="Q3",
            shop_id=make.shop(),
            quarantine_reason="bad_signature",
            **quarantined,
        )


# --- job ---


def test_a_new_job_is_queued_and_due_now(conn: psycopg.Connection, make: Factory) -> None:
    job = make.insert("job", kind="normalize")

    row = conn.execute(
        "SELECT shop_id, state, attempts, run_at <= now() FROM job WHERE id = %s", [job]
    ).fetchone()
    assert row == (None, "queued", 0, True)


def test_a_running_job_records_when_it_was_claimed(conn: psycopg.Connection, make: Factory) -> None:
    make.insert("job", kind="normalize", state="running", claimed_at="2026-12-09T18:00:00Z")

    # Without the time, a job left in 'running' by a crashed worker could never be found.
    with rejected(conn, errors.CheckViolation):
        make.insert("job", kind="normalize", state="running")


def test_a_finished_job_records_when_it_finished(conn: psycopg.Connection, make: Factory) -> None:
    make.insert("job", kind="normalize", state="dead", finished_at="2026-12-09T18:00:00Z")

    with rejected(conn, errors.CheckViolation):
        make.insert("job", kind="normalize", state="done")
    with rejected(conn, errors.CheckViolation):
        make.insert("job", kind="normalize", state="queued", finished_at="2026-12-09T18:00:00Z")


CLAIM_ONE_DUE_JOB = """
    SELECT id FROM job
    WHERE state = 'queued' AND run_at <= now() AND kind = %s
    ORDER BY run_at
    LIMIT 1
    FOR UPDATE SKIP LOCKED
"""


def claim(worker: psycopg.Connection, kind: str) -> UUID | None:
    row = worker.execute(CLAIM_ONE_DUE_JOB, [kind]).fetchone()
    return row[0] if row else None


def test_two_workers_never_claim_the_same_job(database_url: str) -> None:
    # FOR UPDATE locks the row a worker picked; SKIP LOCKED makes the next worker pass over
    # locked rows instead of waiting. Together they hand each job to exactly one worker.
    #
    # Two workers need two connections, and one connection can't see another's uncommitted
    # rows. So this test commits its jobs, under a kind of its own, and deletes them after.
    kind = f"test-claim-{uuid4()}"
    with (
        psycopg.connect(database_url) as setup,
        psycopg.connect(database_url) as worker_a,
        psycopg.connect(database_url) as worker_b,
    ):
        try:
            make = Factory(setup)
            due = {make.insert("job", kind=kind), make.insert("job", kind=kind)}
            make.insert("job", kind=kind, run_at="2999-01-01T00:00:00Z")  # not due yet
            setup.commit()

            first = claim(worker_a, kind)  # worker_a's transaction now holds this row
            second = claim(worker_b, kind)
            third = claim(setup, kind)

            assert {first, second} == due
            assert third is None  # both due jobs are taken, and the future one is not due
        finally:
            worker_a.rollback()
            worker_b.rollback()
            setup.rollback()
            setup.execute("DELETE FROM job WHERE kind = %s", [kind])
            setup.commit()
