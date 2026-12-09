-- migrate:up

-- Infrastructure tables: the raw record of everything that arrives, and the work queue
-- (doc 02 "Infrastructure and control tables"; doc 03 "Ingest fast, think later").
--
-- How they work together when a customer texts the shop:
--   1. The SMS provider calls our webhook. The api verifies the call, masks card and ID
--      numbers, inserts one `inbound_event` row and one `job` row in the same transaction,
--      and answers the provider at once.
--   2. A worker claims the job, reads the event and turns it into a message, a
--      conversation and, later, an AI turn.
-- The slow work never runs inside the webhook request, and nothing is lost if a worker
-- crashes: the event and its job are already stored.
--
-- These are the only two tables whose `shop_id` may be empty. An event arrives before we
-- know which shop it is for, and some jobs (the retention run, for example) belong to no
-- single shop.

-- One row per webhook call, chat message or form post, exactly as received after masking.
CREATE TABLE inbound_event (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    -- Empty until the event has been routed to its shop through `channel_endpoint`.
    shop_id           uuid REFERENCES shop (id),
    -- Where it came from, for example 'twilio_sms', 'web_chat', 'form' or 'jobber'.
    source            text NOT NULL CHECK (source <> ''),
    -- The sender's own id for this event.
    external_id       text NOT NULL CHECK (external_id <> ''),
    -- Masked before it is stored (CLAUDE.md rule 14). Removed after 90 days by the
    -- retention job; the row itself stays.
    payload           jsonb,
    received_at       timestamptz NOT NULL DEFAULT now(),
    status            text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'processed', 'quarantined')),
    processed_at      timestamptz,
    -- Why it was set aside: it failed verification, or no shop matched its address.
    quarantine_reason text,
    UNIQUE (shop_id, id),
    -- Providers retry webhooks and sometimes deliver one twice. The second insert of the
    -- same event is refused, so a replay can never become a second message.
    UNIQUE (source, external_id),
    -- A processed event belongs to a shop.
    CHECK (status <> 'processed' OR (shop_id IS NOT NULL AND processed_at IS NOT NULL)),
    -- A quarantined event has no shop, which keeps it visible to the operator only.
    CHECK (status <> 'quarantined' OR (shop_id IS NULL AND quarantine_reason IS NOT NULL))
);
-- A shop's events in order of arrival.
CREATE INDEX inbound_event_shop_idx ON inbound_event (shop_id, received_at);
-- What still needs attention: unprocessed and quarantined events. Processed rows, the
-- great majority, are left out of the index, which keeps it small.
CREATE INDEX inbound_event_pending_idx ON inbound_event (status, received_at) WHERE status <> 'processed';

-- The work queue. A job is a small instruction such as "normalize event X" or "send the
-- reminder for booking Y at 9 am", stored in the same database as the data it concerns.
-- Enqueueing therefore commits together with the data change: either both happen or
-- neither does.
CREATE TABLE job (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    -- Empty for work that belongs to no single shop.
    shop_id     uuid REFERENCES shop (id),
    -- Which handler runs it, for example 'normalize'.
    kind        text NOT NULL CHECK (kind <> ''),
    -- Ids of the rows to work on. Never message text or contact details.
    payload     jsonb NOT NULL DEFAULT '{}',
    -- Not before this time. A reminder due tomorrow is a job with run_at tomorrow.
    run_at      timestamptz NOT NULL DEFAULT now(),
    -- How many times a worker has started it.
    attempts    integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    -- queued -> running -> done. A job that keeps failing ends as 'dead' (the dead-letter
    -- state), which alerts the operator instead of retrying for ever.
    state       text NOT NULL DEFAULT 'queued' CHECK (state IN ('queued', 'running', 'done', 'dead')),
    -- When a worker took it. A job stuck in 'running' long after this means the worker
    -- died, and the job can be put back in the queue.
    claimed_at  timestamptz,
    finished_at timestamptz,
    -- The kind of error from the last failed attempt. Ids only, like every log.
    last_error  text,
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    CHECK (state <> 'running' OR claimed_at IS NOT NULL),
    CHECK ((state IN ('done', 'dead')) = (finished_at IS NOT NULL))
);
-- Workers ask "which queued jobs are due?" many times a second. This index holds only the
-- queued rows, ordered by when they are due, so that question stays fast however many
-- finished jobs pile up.
CREATE INDEX job_due_idx ON job (run_at) WHERE state = 'queued';
-- Finding jobs stuck in 'running'.
CREATE INDEX job_running_idx ON job (claimed_at) WHERE state = 'running';
-- The operator's dead-letter list.
CREATE INDEX job_dead_idx ON job (finished_at) WHERE state = 'dead';

-- migrate:down

DROP TABLE job;
DROP TABLE inbound_event;
