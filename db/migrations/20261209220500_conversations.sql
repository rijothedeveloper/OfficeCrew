-- migrate:up

-- Core tables, part 3 of 5: conversations, messages, restrictions and AI turns (doc 02).

-- The spine for every channel. A customer has one conversation per shop for good: texts,
-- chats and emails all attach to it, and closing or reopening changes its state instead
-- of creating a second row.
CREATE TABLE conversation (
    id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id              uuid NOT NULL REFERENCES shop (id),
    customer_id          uuid NOT NULL,
    state                text NOT NULL DEFAULT 'open_assistant'
                         CHECK (state IN ('open_assistant', 'open_staff', 'waiting_customer', 'closed')),
    current_channel      channel NOT NULL,
    -- Set on the first customer message and updated if the customer switches language.
    language             language_code,
    -- Private details are shared only while this is set (doc 02 invariant 7).
    identity_verified_at timestamptz,
    -- The staff member who took over. In 'open_staff' the assistant sends no automatic reply.
    staff_takeover_by    uuid,
    last_activity_at     timestamptz NOT NULL DEFAULT now(),
    -- Set on a provisional customer's conversation when it was merged into another.
    merged_into_id       uuid,
    created_at           timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    -- One conversation per customer per shop.
    UNIQUE (shop_id, customer_id),
    FOREIGN KEY (shop_id, customer_id) REFERENCES customer (shop_id, id),
    FOREIGN KEY (shop_id, staff_takeover_by) REFERENCES staff_user (shop_id, id),
    FOREIGN KEY (shop_id, merged_into_id) REFERENCES conversation (shop_id, id),
    CHECK (merged_into_id <> id)
);

-- One message in or out, on any channel. The original text is kept here once; other
-- tables point at the message instead of copying its text.
CREATE TABLE message (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id             uuid NOT NULL REFERENCES shop (id),
    conversation_id     uuid NOT NULL,
    channel             channel NOT NULL,
    direction           text NOT NULL CHECK (direction IN ('inbound', 'outbound')),
    -- Who wrote it. 'system' is a fixed template filled by code.
    sender              text NOT NULL CHECK (sender IN ('customer', 'assistant', 'staff', 'system')),
    staff_user_id       uuid,
    -- Empty once the retention job has removed the text; the row itself stays.
    body                text,
    -- The provider's own id for the message, when it has one.
    provider_message_id text,
    -- When it was sent or received.
    occurred_at         timestamptz NOT NULL DEFAULT now(),
    delivery_state      text,
    created_at          timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    -- A provider may deliver the same webhook twice; the second insert is refused, so
    -- replays are harmless.
    UNIQUE (shop_id, channel, provider_message_id),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id),
    FOREIGN KEY (shop_id, staff_user_id) REFERENCES staff_user (shop_id, id),
    CHECK ((direction = 'inbound') = (sender = 'customer')),
    CHECK ((sender = 'staff') = (staff_user_id IS NOT NULL))
);
CREATE INDEX message_conversation_idx ON message (shop_id, conversation_id, occurred_at);

-- A stop on contacting someone (BR55). It applies across every matching conversation and
-- is never deleted. It sits on a contact point (this number) or on a customer (every way
-- of reaching this person), never both.
CREATE TABLE restriction (
    id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id                uuid NOT NULL REFERENCES shop (id),
    contact_point_id       uuid,
    customer_id            uuid,
    -- 'sales' blocks app-started messages; 'all' blocks everything on the channel except
    -- the opt-out confirmation and the urgent safety notice.
    scope                  text NOT NULL CHECK (scope IN ('sales', 'all')),
    channel                text NOT NULL
                           CHECK (channel IN ('sms', 'web_chat', 'email', 'voice', 'thumbtack', 'angi', 'all')),
    reason                 text NOT NULL CHECK (reason <> ''),
    -- The message that caused it, when there was one.
    source_message_id      uuid,
    detected_by            text NOT NULL CHECK (detected_by IN ('rules', 'model', 'provider', 'staff')),
    -- 'pending_review' is already in force; it only marks a model-raised flag that staff
    -- still have to confirm or dismiss (BR56).
    state                  text NOT NULL DEFAULT 'active'
                           CHECK (state IN ('pending_review', 'active', 'released', 'dismissed')),
    reviewed_by            uuid,
    reviewed_at            timestamptz,
    dismissed_reason       text,
    -- The new consent that released it.
    released_by_consent_id uuid,
    released_at            timestamptz,
    created_at             timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, contact_point_id) REFERENCES contact_point (shop_id, id),
    FOREIGN KEY (shop_id, customer_id) REFERENCES customer (shop_id, id),
    FOREIGN KEY (shop_id, source_message_id) REFERENCES message (shop_id, id),
    FOREIGN KEY (shop_id, reviewed_by) REFERENCES staff_user (shop_id, id),
    FOREIGN KEY (shop_id, released_by_consent_id) REFERENCES consent (shop_id, id),
    CHECK (num_nonnulls(contact_point_id, customer_id) = 1),
    -- Only a model-raised flag waits for review, and only such a flag can be dismissed:
    -- "the only way a restriction ends without new consent" (BR56).
    CHECK (state NOT IN ('pending_review', 'dismissed') OR detected_by = 'model'),
    CHECK (state <> 'dismissed' OR (dismissed_reason IS NOT NULL AND reviewed_by IS NOT NULL)),
    -- Every other restriction ends only with a new consent row.
    CHECK ((state = 'released') = (released_by_consent_id IS NOT NULL))
);
CREATE INDEX restriction_contact_point_idx ON restriction (shop_id, contact_point_id);
CREATE INDEX restriction_customer_idx ON restriction (shop_id, customer_id);

-- One step of the assistant's work: the inbound messages it covered, what the model was
-- given, what it drafted, what the verifier said, and how it ended. The engine keeps no
-- memory of its own; everything it needs next time is in rows like this one.
CREATE TABLE turn (
    id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id              uuid NOT NULL REFERENCES shop (id),
    conversation_id      uuid NOT NULL,
    inbound_message_ids  uuid[] NOT NULL DEFAULT '{}',
    state                text NOT NULL DEFAULT 'received'
                         CHECK (state IN ('received', 'checked', 'drafting', 'verifying', 'blocked',
                                          'awaiting_approval', 'sent', 'handed_off', 'failed', 'discarded')),
    -- Empty when the turn ended before any model call, for example at the safety gate.
    model                text,
    prompt_version       text,
    -- Where the context given to the model is stored; removed after 90 days.
    context_snapshot_ref text,
    -- The structured footer of the reply: claims with their sources, proposed actions,
    -- handoff flag and reason, summary update (doc 05).
    footer               jsonb,
    verifier_result      jsonb,
    started_at           timestamptz NOT NULL DEFAULT now(),
    finished_at          timestamptz,
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id)
);
CREATE INDEX turn_conversation_idx ON turn (shop_id, conversation_id, started_at);

-- One tool the model called during a turn: a read tool or an action proposal.
CREATE TABLE tool_call (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id    uuid NOT NULL REFERENCES shop (id),
    turn_id    uuid NOT NULL,
    -- Order within the turn, starting at 1.
    position   integer NOT NULL CHECK (position >= 1),
    tool       text NOT NULL CHECK (tool <> ''),
    arguments  jsonb NOT NULL,
    -- Removed after 90 days.
    result     jsonb,
    error      text,
    latency_ms integer CHECK (latency_ms >= 0),
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (turn_id, position),
    FOREIGN KEY (shop_id, turn_id) REFERENCES turn (shop_id, id)
);

-- migrate:down

DROP TABLE tool_call;
DROP TABLE turn;
DROP TABLE restriction;
DROP TABLE message;
DROP TABLE conversation;
