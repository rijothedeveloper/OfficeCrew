-- migrate:up

-- Learning tables: how a shop's knowledge and tone improve over time, always through a
-- person (doc 02 "Onboarding, language and learning"; BR41, BR43, BR44, BR45).
--
-- Three loops, each ending in a human decision:
--   * Website import: the app reads the shop's site and drafts facts. The owner approves,
--     edits or discards each draft. Only an approved draft becomes a knowledge item.
--   * Approved examples: a reply staff approved becomes an example of how this shop
--     phrases things. Names, prices and dates are replaced by placeholders first, so an
--     example carries wording only and is never a source of facts.
--   * Knowledge gaps: questions the assistant could not answer are counted each week.
--     The owner closes a gap by approving a new fact; the assistant never adds one itself.

-- One read of the shop's website.
CREATE TABLE knowledge_import (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id     uuid NOT NULL REFERENCES shop (id),
    site_url    text NOT NULL CHECK (site_url <> ''),
    status      text NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'completed', 'failed')),
    pages_read  integer NOT NULL DEFAULT 0 CHECK (pages_read >= 0),
    started_by  uuid,
    started_at  timestamptz NOT NULL DEFAULT now(),
    finished_at timestamptz,
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, started_by) REFERENCES staff_user (shop_id, id),
    CHECK ((status = 'running') = (finished_at IS NULL))
);

-- A fact, service or FAQ proposed from a page of the site, waiting for the owner.
--
-- This table deliberately has no link to messages, turns or reply drafts, and nothing on
-- the reply path links to it. With no path from a reply to a knowledge draft, unapproved
-- text can't be cited. A test checks this stays true.
CREATE TABLE knowledge_draft (
    id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id               uuid NOT NULL REFERENCES shop (id),
    knowledge_import_id   uuid NOT NULL,
    -- The page it was read from, and when.
    source_url            text NOT NULL CHECK (source_url <> ''),
    fetched_at            timestamptz NOT NULL,
    proposed_kind         text NOT NULL CHECK (proposed_kind IN ('fact', 'service', 'faq')),
    -- The proposed fields; their shape depends on the kind.
    content               jsonb NOT NULL,
    -- Set when a re-read proposes a change to a fact that already exists. The approved
    -- item is never overwritten; approving this draft adds its next version (BR41).
    target_key            text,
    -- Prices and service areas get a second look from the owner.
    flagged_for_attention boolean NOT NULL DEFAULT false,
    state                 text NOT NULL DEFAULT 'draft'
                          CHECK (state IN ('draft', 'approved', 'edited', 'discarded')),
    reviewer_id           uuid,
    reviewed_at           timestamptz,
    created_at            timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, knowledge_import_id) REFERENCES knowledge_import (shop_id, id),
    FOREIGN KEY (shop_id, reviewer_id) REFERENCES staff_user (shop_id, id),
    -- Every state except 'draft' is a person's decision and names that person.
    CHECK ((state = 'draft') = (reviewer_id IS NULL)),
    CHECK ((reviewer_id IS NULL) = (reviewed_at IS NULL))
);
CREATE INDEX knowledge_draft_import_idx ON knowledge_draft (shop_id, knowledge_import_id);
-- The owner's review queue.
CREATE INDEX knowledge_draft_state_idx ON knowledge_draft (shop_id, state);

-- An approved item or service can say which draft it came from.
ALTER TABLE knowledge_item ADD COLUMN source_draft_id uuid;
ALTER TABLE knowledge_item ADD CONSTRAINT knowledge_item_source_draft_fkey
    FOREIGN KEY (shop_id, source_draft_id) REFERENCES knowledge_draft (shop_id, id);
ALTER TABLE bookable_service ADD COLUMN source_draft_id uuid;
ALTER TABLE bookable_service ADD CONSTRAINT bookable_service_source_draft_fkey
    FOREIGN KEY (shop_id, source_draft_id) REFERENCES knowledge_draft (shop_id, id);

-- A staff-approved reply kept as a sample of the shop's phrasing (BR44). The model is
-- shown the two or three most similar examples so its reply sounds like the shop.
CREATE TABLE approved_example (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id           uuid NOT NULL REFERENCES shop (id),
    -- The reply it was made from.
    source_message_id uuid NOT NULL,
    topic             text NOT NULL CHECK (topic <> ''),
    channel           channel NOT NULL,
    language          language_code NOT NULL,
    -- The reply with names, numbers, addresses, prices, dates and times replaced by
    -- placeholders such as {price}. Empty until the nightly redaction has run.
    redacted_text     text,
    -- The ids of the knowledge item, service and policy versions the reply relied on.
    -- When one of them gets a newer version, the example is retired.
    depends_on_ids    uuid[] NOT NULL DEFAULT '{}',
    -- candidate: not yet shown to the model. active: in use. retired: no longer used.
    state             text NOT NULL DEFAULT 'candidate' CHECK (state IN ('candidate', 'active', 'retired')),
    -- An example lapses after 180 days unless fresh use confirms it.
    expires_at        timestamptz NOT NULL DEFAULT now() + interval '180 days',
    retired_at        timestamptz,
    retired_reason    text,
    created_at        timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    -- One example per approved reply.
    UNIQUE (shop_id, source_message_id),
    FOREIGN KEY (shop_id, source_message_id) REFERENCES message (shop_id, id),
    -- Nothing unredacted can be active.
    CHECK (state <> 'active' OR redacted_text IS NOT NULL),
    CHECK ((state = 'retired') = (retired_at IS NOT NULL))
);
-- A GIN index answers "which rows have this id anywhere in their array?", which is what
-- retiring the examples that depend on a changed fact needs.
CREATE INDEX approved_example_depends_on_idx ON approved_example USING gin (depends_on_ids);
CREATE INDEX approved_example_state_idx ON approved_example (shop_id, state, language);

-- An embedding now belongs to exactly one knowledge item or one approved example.
ALTER TABLE embedding ADD COLUMN approved_example_id uuid;
ALTER TABLE embedding ADD CONSTRAINT embedding_approved_example_fkey
    FOREIGN KEY (shop_id, approved_example_id) REFERENCES approved_example (shop_id, id);
ALTER TABLE embedding ADD CONSTRAINT embedding_approved_example_model_key
    UNIQUE (approved_example_id, model);
ALTER TABLE embedding ALTER COLUMN knowledge_item_id DROP NOT NULL;
ALTER TABLE embedding ADD CONSTRAINT embedding_one_owner_check
    CHECK (num_nonnulls(knowledge_item_id, approved_example_id) = 1);

-- A question customers asked that no approved fact answered, counted per week for the
-- owner's report (W19).
CREATE TABLE knowledge_gap (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id           uuid NOT NULL REFERENCES shop (id),
    -- The Monday of the week counted.
    week_start        date NOT NULL,
    topic_label       text NOT NULL CHECK (topic_label <> ''),
    question_count    integer NOT NULL CHECK (question_count >= 1),
    conversation_ids  uuid[] NOT NULL DEFAULT '{}',
    state             text NOT NULL DEFAULT 'open' CHECK (state IN ('open', 'resolved', 'dismissed')),
    -- The fact the owner approved to close the gap (BR45).
    resolving_item_id uuid,
    created_at        timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (shop_id, week_start, topic_label),
    FOREIGN KEY (shop_id, resolving_item_id) REFERENCES knowledge_item (shop_id, id),
    CHECK ((state = 'resolved') = (resolving_item_id IS NOT NULL))
);

-- Something the staff copilot offered: a summary, a reply, a next step, or a cleaned-up
-- dictation. Copilot replies go through the verifier like the assistant's own. Staff
-- may send despite a warning, and the reason they gave is kept here (BR43).
CREATE TABLE copilot_suggestion (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id         uuid NOT NULL REFERENCES shop (id),
    conversation_id uuid NOT NULL,
    staff_user_id   uuid,
    kind            text NOT NULL CHECK (kind IN ('summary', 'reply', 'next_step', 'dictation')),
    text            text NOT NULL CHECK (text <> ''),
    verifier_result jsonb,
    -- Empty until the staff member takes it or passes on it.
    accepted        boolean,
    override_reason text,
    created_at      timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id),
    FOREIGN KEY (shop_id, staff_user_id) REFERENCES staff_user (shop_id, id)
);
CREATE INDEX copilot_suggestion_conversation_idx ON copilot_suggestion (shop_id, conversation_id, created_at);

-- migrate:down

DROP TABLE copilot_suggestion;
DROP TABLE knowledge_gap;
-- Embeddings of examples can't exist once the column is gone; they can be rebuilt.
DELETE FROM embedding WHERE knowledge_item_id IS NULL;
ALTER TABLE embedding DROP CONSTRAINT embedding_one_owner_check;
ALTER TABLE embedding ALTER COLUMN knowledge_item_id SET NOT NULL;
ALTER TABLE embedding DROP CONSTRAINT embedding_approved_example_model_key;
ALTER TABLE embedding DROP CONSTRAINT embedding_approved_example_fkey;
ALTER TABLE embedding DROP COLUMN approved_example_id;
DROP TABLE approved_example;
ALTER TABLE bookable_service DROP CONSTRAINT bookable_service_source_draft_fkey;
ALTER TABLE bookable_service DROP COLUMN source_draft_id;
ALTER TABLE knowledge_item DROP CONSTRAINT knowledge_item_source_draft_fkey;
ALTER TABLE knowledge_item DROP COLUMN source_draft_id;
DROP TABLE knowledge_draft;
DROP TABLE knowledge_import;
