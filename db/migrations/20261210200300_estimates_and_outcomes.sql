-- migrate:up

-- Pilot workflow tables, part 2 of 3: estimate follow-up ("Quote Rescue", W10), the
-- secure quote link (W15), and what came of the work (doc 02).
--
-- The shape: a `decision` is one open estimate we are following up with one household.
-- Each version of the estimate's terms is an `estimate_revision`. A `quote_link` lets
-- the customer open one revision in the browser. A `job_record` and its
-- `financial_entry` rows record the outcome.

-- One estimate awaiting the customer's decision. Its `state` follows the state machine
-- in doc 02: it has exactly one work state at a time.
CREATE TABLE decision (
    id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id        uuid NOT NULL REFERENCES shop (id),
    customer_id    uuid NOT NULL,
    site_id        uuid,
    -- The estimate's number in the job system or the uploaded file.
    job_ref        text NOT NULL CHECK (job_ref <> ''),
    state          text NOT NULL DEFAULT 'needs_review'
                   CHECK (state IN ('needs_review', 'held', 'awaiting_approval', 'ready', 'deferred',
                                    'awaiting_reply', 'in_conversation', 'with_staff', 'closed')),
    -- Why it is on hold: a failed check or missing data.
    hold_reason    text,
    -- When to look at a deferred decision again.
    deferred_until timestamptz,
    -- Which group of the pilot comparison this household is in, assigned once.
    cohort         text,
    close_outcome  text CHECK (close_outcome IN ('accepted', 'declined', 'no_response', 'other')),
    close_reason   text,
    created_at     timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    -- Importing the same file twice finds the estimate already here and changes nothing.
    UNIQUE (shop_id, job_ref),
    FOREIGN KEY (shop_id, customer_id) REFERENCES customer (shop_id, id),
    FOREIGN KEY (shop_id, site_id) REFERENCES site (shop_id, id),
    -- A state that needs an explanation can't be entered without it.
    CHECK ((state = 'held') = (hold_reason IS NOT NULL)),
    CHECK (state <> 'deferred' OR deferred_until IS NOT NULL),
    CHECK ((state = 'closed') = (close_outcome IS NOT NULL))
);
CREATE INDEX decision_customer_idx ON decision (shop_id, customer_id);
-- The follow-up worker looks for decisions by state.
CREATE INDEX decision_state_idx ON decision (shop_id, state);

-- One version of an estimate's amount and terms. Insert-only: a changed estimate is a new
-- revision, and reminders cite only the latest delivered one (BR25).
CREATE TABLE estimate_revision (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id       uuid NOT NULL REFERENCES shop (id),
    decision_id   uuid NOT NULL,
    revision      integer NOT NULL CHECK (revision >= 1),
    -- The row's id in the source system or file.
    source_row_id text NOT NULL CHECK (source_row_id <> ''),
    amount_cents  integer NOT NULL CHECK (amount_cents >= 0),
    terms         text,
    valid_until   timestamptz,
    -- When the shop gave this revision to the customer. Reminder days count from here.
    delivered_at  timestamptz,
    created_at    timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (decision_id, revision),
    -- A replayed import is refused instead of creating a duplicate revision.
    UNIQUE (decision_id, source_row_id),
    FOREIGN KEY (shop_id, decision_id) REFERENCES decision (shop_id, id)
);

-- A private link to one revision for one recipient (W15). The link carries a long random
-- token; only its hash is stored, so the table alone can't be used to open anyone's quote.
CREATE TABLE quote_link (
    id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id              uuid NOT NULL REFERENCES shop (id),
    decision_id          uuid NOT NULL,
    estimate_revision_id uuid NOT NULL,
    -- Who the link was made for.
    contact_point_id     uuid NOT NULL,
    token_hash           text NOT NULL CHECK (token_hash <> ''),
    -- The quote's valid-until date, or 30 days, whichever comes first (BR33).
    expires_at           timestamptz NOT NULL,
    -- Set when a newer revision replaces this one; the page then shows no amounts.
    revoked_at           timestamptz,
    created_at           timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (token_hash),
    FOREIGN KEY (shop_id, decision_id) REFERENCES decision (shop_id, id),
    FOREIGN KEY (shop_id, estimate_revision_id) REFERENCES estimate_revision (shop_id, id),
    FOREIGN KEY (shop_id, contact_point_id) REFERENCES contact_point (shop_id, id)
);
CREATE INDEX quote_link_decision_idx ON quote_link (shop_id, decision_id);

-- What came of the work: accepted, scheduled, completed, with dates. It hangs off a
-- decision now; a service request can own one too once that table exists.
CREATE TABLE job_record (
    id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id        uuid NOT NULL REFERENCES shop (id),
    decision_id    uuid NOT NULL,
    job_system_ref text,
    -- Milestone name to date, for example {"accepted": "2026-12-11"}.
    milestones     jsonb NOT NULL DEFAULT '{}',
    created_at     timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, decision_id) REFERENCES decision (shop_id, id)
);
CREATE INDEX job_record_decision_idx ON job_record (shop_id, decision_id);

-- Money recorded against a job, for the pilot's results. Insert-only: a correction is a
-- new row (a refund), never an edit. OfficeCrew takes no payments; these are imported.
CREATE TABLE financial_entry (
    id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id       uuid NOT NULL REFERENCES shop (id),
    job_record_id uuid NOT NULL,
    type          text NOT NULL CHECK (type IN ('receipt', 'refund', 'cost', 'lead_fee', 'lead_refund')),
    -- Always zero or more; the type says which way the money went.
    amount_cents  integer NOT NULL CHECK (amount_cents >= 0),
    -- The entry's id in the system it was read from.
    external_id   text,
    occurred_at   timestamptz NOT NULL DEFAULT now(),
    created_at    timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    -- Reading the same payment twice is refused.
    UNIQUE (shop_id, external_id),
    FOREIGN KEY (shop_id, job_record_id) REFERENCES job_record (shop_id, id)
);
CREATE INDEX financial_entry_job_record_idx ON financial_entry (shop_id, job_record_id);

-- A draft can now belong to a decision instead of a conversation: an estimate reminder
-- is written before the customer has said anything. It must belong to exactly one.
ALTER TABLE draft ADD COLUMN decision_id uuid;
ALTER TABLE draft ADD CONSTRAINT draft_decision_fkey
    FOREIGN KEY (shop_id, decision_id) REFERENCES decision (shop_id, id);
ALTER TABLE draft ALTER COLUMN conversation_id DROP NOT NULL;
ALTER TABLE draft ADD CONSTRAINT draft_one_owner_check
    CHECK (num_nonnulls(conversation_id, decision_id) = 1);
CREATE INDEX draft_decision_idx ON draft (shop_id, decision_id);

-- migrate:down

-- Drafts that belong only to a decision can't exist once the column is gone.
DELETE FROM draft WHERE conversation_id IS NULL;
DROP INDEX draft_decision_idx;
ALTER TABLE draft DROP CONSTRAINT draft_one_owner_check;
ALTER TABLE draft ALTER COLUMN conversation_id SET NOT NULL;
ALTER TABLE draft DROP CONSTRAINT draft_decision_fkey;
ALTER TABLE draft DROP COLUMN decision_id;
DROP TABLE financial_entry;
DROP TABLE job_record;
DROP TABLE quote_link;
DROP TABLE estimate_revision;
DROP TABLE decision;
