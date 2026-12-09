-- migrate:up

-- Core tables, part 4 of 5: what the assistant proposes, what staff approve, and what the
-- dispatcher actually does (doc 02; CLAUDE.md rules 2 to 4).
--
-- The path of one outgoing message:
--   draft (proposed text) -> approval (a person agrees) -> action (the dispatcher sends it)
-- Anything that is not a message (a callback, a booking) is an action_proposal instead of
-- a draft, and follows the same path.

-- A proposed message. An edit by staff is a new row pointing at the one it revises, so
-- the text that was approved can never change underneath the approval.
CREATE TABLE draft (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id           uuid NOT NULL REFERENCES shop (id),
    -- A draft may also belong to an estimate decision instead; that column arrives with
    -- the decision table.
    conversation_id   uuid NOT NULL,
    -- The turn that wrote it; empty for a draft written or edited by staff.
    turn_id           uuid,
    revises_id        uuid,
    written_by        uuid,
    channel           channel NOT NULL,
    language          language_code NOT NULL,
    content           text NOT NULL CHECK (content <> ''),
    -- The knowledge items and tool results the text relies on, cited as key@version.
    sources           jsonb NOT NULL DEFAULT '[]',
    policy_version_id uuid,
    created_at        timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id),
    FOREIGN KEY (shop_id, turn_id) REFERENCES turn (shop_id, id),
    FOREIGN KEY (shop_id, revises_id) REFERENCES draft (shop_id, id),
    FOREIGN KEY (shop_id, written_by) REFERENCES staff_user (shop_id, id),
    FOREIGN KEY (shop_id, policy_version_id) REFERENCES policy_version (shop_id, id),
    CHECK (revises_id <> id)
);
CREATE INDEX draft_conversation_idx ON draft (shop_id, conversation_id, created_at);
-- A turn writes at most one reply (BR09).
CREATE UNIQUE INDEX draft_turn_key ON draft (turn_id) WHERE turn_id IS NOT NULL;

-- A proposed step that is not a message: a callback, a move to another channel, a service
-- request, a booking, a move or a cancel. The model's tools can only create these rows;
-- nothing happens until the dispatcher picks one up.
CREATE TABLE action_proposal (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id         uuid NOT NULL REFERENCES shop (id),
    conversation_id uuid NOT NULL,
    turn_id         uuid,
    tool_call_id    uuid,
    kind            action_proposal_kind NOT NULL,
    payload         jsonb NOT NULL,
    state           text NOT NULL DEFAULT 'proposed'
                    CHECK (state IN ('proposed', 'approved', 'rejected', 'expired', 'dispatched')),
    expires_at      timestamptz,
    created_at      timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id),
    FOREIGN KEY (shop_id, turn_id) REFERENCES turn (shop_id, id),
    FOREIGN KEY (shop_id, tool_call_id) REFERENCES tool_call (shop_id, id)
);
CREATE INDEX action_proposal_conversation_idx ON action_proposal (shop_id, conversation_id, created_at);

-- A person's agreement to exactly one draft or one action proposal. It binds the exact
-- text, recipient, purpose and facts through a hash; if any of them changes, or after
-- its expiry, it no longer counts (BR23).
CREATE TABLE approval (
    id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id            uuid NOT NULL REFERENCES shop (id),
    draft_id           uuid,
    action_proposal_id uuid,
    approver_id        uuid NOT NULL,
    bound_facts_hash   text NOT NULL CHECK (bound_facts_hash <> ''),
    state              text NOT NULL DEFAULT 'active'
                       CHECK (state IN ('active', 'used', 'expired', 'invalidated')),
    expires_at         timestamptz NOT NULL,
    created_at         timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, draft_id) REFERENCES draft (shop_id, id),
    FOREIGN KEY (shop_id, action_proposal_id) REFERENCES action_proposal (shop_id, id),
    FOREIGN KEY (shop_id, approver_id) REFERENCES staff_user (shop_id, id),
    CHECK (num_nonnulls(draft_id, action_proposal_id) = 1)
);
CREATE INDEX approval_draft_idx ON approval (shop_id, draft_id);
CREATE INDEX approval_action_proposal_idx ON approval (shop_id, action_proposal_id);

-- One outside effect: a send, a calendar write, a job-system write. The row is reserved in
-- a transaction before the provider is called, and a retry reuses the same row, so the
-- effect happens at most once (CLAUDE.md rule 3).
CREATE TABLE action (
    id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id            uuid NOT NULL REFERENCES shop (id),
    kind               action_kind NOT NULL,
    -- Built from what the action is for. A second attempt computes the same key and is
    -- refused by the unique constraint below.
    idempotency_key    text NOT NULL CHECK (idempotency_key <> ''),
    state              text NOT NULL DEFAULT 'reserved'
                       CHECK (state IN ('reserved', 'submitted', 'accepted', 'delivered', 'failed',
                                        'canceled', 'uncertain')),
    conversation_id    uuid,
    -- Who a send goes to.
    contact_point_id   uuid,
    -- What is being carried out: a draft, a proposal, or a fixed template.
    draft_id           uuid,
    action_proposal_id uuid,
    system_template_id uuid,
    approval_id        uuid,
    -- A booking, move or cancel is two chained actions under one approval: the calendar
    -- write, then the confirmation. The second points at the first here.
    previous_action_id uuid,
    payload            jsonb NOT NULL DEFAULT '{}',
    -- The provider's id for the effect, once it has accepted it.
    provider_ref       text,
    failure_reason     text,
    reserved_at        timestamptz NOT NULL DEFAULT now(),
    submitted_at       timestamptz,
    UNIQUE (shop_id, id),
    UNIQUE (shop_id, idempotency_key),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id),
    FOREIGN KEY (shop_id, contact_point_id) REFERENCES contact_point (shop_id, id),
    FOREIGN KEY (shop_id, draft_id) REFERENCES draft (shop_id, id),
    FOREIGN KEY (shop_id, action_proposal_id) REFERENCES action_proposal (shop_id, id),
    FOREIGN KEY (shop_id, system_template_id) REFERENCES system_template (shop_id, id),
    FOREIGN KEY (shop_id, approval_id) REFERENCES approval (shop_id, id),
    FOREIGN KEY (shop_id, previous_action_id) REFERENCES action (shop_id, id),
    CHECK (previous_action_id <> id)
);
-- An approval starts at most one chain of actions (doc 02 invariant 2). Later links of the
-- chain carry previous_action_id and are not counted.
CREATE UNIQUE INDEX action_approval_root_key ON action (approval_id)
    WHERE approval_id IS NOT NULL AND previous_action_id IS NULL;
-- The dispatcher and the reconciler look for actions by state.
CREATE INDEX action_state_idx ON action (shop_id, state);

-- Work for a person at the shop: a handoff, a callback, a review (W14).
CREATE TABLE task (
    id                      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id                 uuid NOT NULL REFERENCES shop (id),
    type                    text NOT NULL CHECK (type <> ''),
    -- The exact question the customer asked.
    question                text NOT NULL CHECK (question <> ''),
    conversation_id         uuid,
    customer_preferred_time text,
    promise_made            text,
    urgent                  boolean NOT NULL DEFAULT false,
    owner_id                uuid NOT NULL,
    backup_id               uuid,
    due_at                  timestamptz NOT NULL,
    -- Reporting keeps the first deadline even when the task is deferred.
    original_due_at         timestamptz NOT NULL,
    state                   text NOT NULL DEFAULT 'open'
                            CHECK (state IN ('open', 'acknowledged', 'overdue', 'transferred', 'resolved')),
    -- The action taken and its result.
    resolution              text,
    resolved_by             uuid,
    resolved_at             timestamptz,
    created_at              timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id),
    FOREIGN KEY (shop_id, owner_id) REFERENCES staff_user (shop_id, id),
    FOREIGN KEY (shop_id, backup_id) REFERENCES staff_user (shop_id, id),
    FOREIGN KEY (shop_id, resolved_by) REFERENCES staff_user (shop_id, id),
    CHECK ((state = 'resolved') = (resolution IS NOT NULL AND resolved_at IS NOT NULL))
);
-- The staff queue: open work, soonest first.
CREATE INDEX task_queue_idx ON task (shop_id, state, due_at);

-- migrate:down

DROP TABLE task;
DROP TABLE action;
DROP TABLE approval;
DROP TABLE action_proposal;
DROP TABLE draft;
