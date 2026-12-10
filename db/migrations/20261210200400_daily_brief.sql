-- migrate:up

-- Pilot workflow tables, part 3 of 3: the owner's morning brief (W21).

-- A staff member's choice to get the brief on one channel. Each person opts in for
-- themselves (BR53). Opting out fills `opted_out_at`; the row stays as the record of when
-- they were subscribed, and opting in again later is a new row.
CREATE TABLE brief_subscription (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id         uuid NOT NULL REFERENCES shop (id),
    staff_user_id   uuid NOT NULL,
    channel         text NOT NULL CHECK (channel IN ('sms', 'email')),
    -- Local time in the shop's timezone.
    send_time       time NOT NULL DEFAULT '07:00',
    -- When and how the person agreed.
    opted_in_at     timestamptz NOT NULL DEFAULT now(),
    opt_in_evidence jsonb NOT NULL DEFAULT '{}',
    opted_out_at    timestamptz,
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, staff_user_id) REFERENCES staff_user (shop_id, id),
    CHECK (opted_out_at IS NULL OR opted_out_at >= opted_in_at)
);
-- At most one live subscription per person and channel.
CREATE UNIQUE INDEX brief_subscription_live_key ON brief_subscription (staff_user_id, channel)
    WHERE opted_out_at IS NULL;

-- The brief sent for one day, kept for audit. The numbers are computed by code; the text
-- carries counts and first names only, never phone numbers, addresses, amounts or
-- message text (BR52).
CREATE TABLE daily_brief (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id    uuid NOT NULL REFERENCES shop (id),
    brief_date date NOT NULL,
    -- Yesterday's counts: conversations, bookings, handoffs and so on.
    metrics    jsonb NOT NULL,
    -- The one or two items that most need the owner.
    highlights jsonb NOT NULL DEFAULT '[]',
    text       text NOT NULL CHECK (text <> ''),
    -- The send actions that delivered it, one per recipient.
    action_ids uuid[] NOT NULL DEFAULT '{}',
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    -- One brief per shop per day, however often the job runs.
    UNIQUE (shop_id, brief_date)
);

-- migrate:down

DROP TABLE daily_brief;
DROP TABLE brief_subscription;
