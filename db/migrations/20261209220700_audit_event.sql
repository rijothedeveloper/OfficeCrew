-- migrate:up

-- Core tables, part 5 of 5: the audit log (doc 02).

-- A record of every decision and change: who did what to which row, and why. Insert-only.
-- `before` and `after` hold field names, ids and hashes of values, never message text or
-- contact details, so an audit row can be kept after the content it describes is removed.
CREATE TABLE audit_event (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id     uuid NOT NULL REFERENCES shop (id),
    actor_kind  text NOT NULL CHECK (actor_kind IN ('staff', 'assistant', 'system', 'operator', 'customer')),
    -- The staff user or operator; empty for the assistant, the system and customers.
    actor_id    uuid,
    -- Which row: the table name and the row's id.
    entity      text NOT NULL CHECK (entity <> ''),
    entity_id   uuid NOT NULL,
    -- What happened, for example 'state_changed' or 'merged'.
    event       text NOT NULL CHECK (event <> ''),
    before      jsonb,
    after       jsonb,
    reason      text,
    occurred_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id)
);
-- The history of one row, oldest first.
CREATE INDEX audit_event_entity_idx ON audit_event (shop_id, entity, entity_id, occurred_at);

-- migrate:down

DROP TABLE audit_event;
