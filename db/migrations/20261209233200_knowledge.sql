-- migrate:up

-- Knowledge tables: the approved facts the assistant may state, the services it may
-- book, and how the shop wants to sound (doc 02; W02; CLAUDE.md rules 5, 9 and 10).
--
-- Versions are new rows. A knowledge item or service is never edited: a change inserts a
-- row with the same key and the next version number. A reply cites its sources as
-- `key@version`, and because rows never change, that citation always shows exactly the
-- text the assistant relied on, even years later.
--
-- There is no "active" column to switch off. Withdrawing a fact inserts a `retirement`
-- row instead, so the history of what was in force, and when, is never overwritten.

-- One approved fact: opening hours, the service area, a warranty term, a price.
CREATE TABLE knowledge_item (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id         uuid NOT NULL REFERENCES shop (id),
    -- Stable name of the fact across its versions, for example 'hours' or 'service-area'.
    item_key        text NOT NULL CHECK (item_key <> ''),
    version         integer NOT NULL CHECK (version >= 1),
    -- Groups facts, and decides which ones the assistant may answer on its own (doc 05).
    topic           text NOT NULL CHECK (topic <> ''),
    -- The fact itself, stored once. The embedding model handles English and Spanish, so a
    -- question in Spanish still finds it.
    text            text NOT NULL CHECK (text <> ''),
    -- Where the fact came from: a page of the shop's site, the owner, a document.
    source          text,
    -- A fact can be approved ahead of time, such as a price that starts in January, or
    -- given an end, such as a rebate. Outside this window it is not used.
    effective_from  timestamptz NOT NULL DEFAULT now(),
    effective_until timestamptz,
    -- The person who approved it. Nothing is used in a reply until the owner approves it.
    reviewer_id     uuid NOT NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (shop_id, item_key, version),
    FOREIGN KEY (shop_id, reviewer_id) REFERENCES staff_user (shop_id, id),
    CHECK (effective_until IS NULL OR effective_until > effective_from)
);

-- A standard visit the assistant may offer and book (W02, BR30).
CREATE TABLE bookable_service (
    id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id                uuid NOT NULL REFERENCES shop (id),
    service_key            text NOT NULL CHECK (service_key <> ''),
    version                integer NOT NULL CHECK (version >= 1),
    name                   text NOT NULL CHECK (name <> ''),
    -- Whole cents, so $89 is 8900. Money is never stored as a decimal fraction, which
    -- can't hold amounts like 0.10 exactly.
    price_cents            integer NOT NULL CHECK (price_cents >= 0),
    -- How long the technician is on site. Used to find slots.
    duration_minutes       integer NOT NULL CHECK (duration_minutes > 0),
    -- The promise made to the customer ("between 1 and 3 pm"), separate from the planned
    -- start and duration.
    arrival_window_minutes integer NOT NULL DEFAULT 120 CHECK (arrival_window_minutes > 0),
    included               text,
    eligible_equipment     text,
    cancellation_terms     text,
    reviewer_id            uuid NOT NULL,
    created_at             timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (shop_id, service_key, version),
    FOREIGN KEY (shop_id, reviewer_id) REFERENCES staff_user (shop_id, id)
);

-- How the shop wants the assistant to sound. Versioned like its policies; the highest
-- version is the one in use.
CREATE TABLE style_profile (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id          uuid NOT NULL REFERENCES shop (id),
    version          integer NOT NULL CHECK (version >= 1),
    formality        text NOT NULL CHECK (formality <> ''),
    emoji_allowed    boolean NOT NULL DEFAULT false,
    sign_off         text,
    phrases_to_use   text[] NOT NULL DEFAULT '{}',
    phrases_to_avoid text[] NOT NULL DEFAULT '{}',
    -- The languages the assistant may reply in; anything else is handed to staff (BR12).
    languages        text[] NOT NULL DEFAULT '{en}'
                     CHECK (cardinality(languages) >= 1 AND languages <@ ARRAY['en', 'es']),
    approved_by      uuid NOT NULL,
    created_at       timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (shop_id, version),
    FOREIGN KEY (shop_id, approved_by) REFERENCES staff_user (shop_id, id)
);

-- Withdraws one version of a knowledge item or a service without touching it. A key is
-- withdrawn while its highest version has a retirement row; approving a new version
-- brings the key back.
CREATE TABLE retirement (
    id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id             uuid NOT NULL REFERENCES shop (id),
    knowledge_item_id   uuid,
    bookable_service_id uuid,
    retired_by          uuid NOT NULL,
    reason              text,
    retired_at          timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    -- A version is retired at most once.
    UNIQUE (knowledge_item_id),
    UNIQUE (bookable_service_id),
    FOREIGN KEY (shop_id, knowledge_item_id) REFERENCES knowledge_item (shop_id, id),
    FOREIGN KEY (shop_id, bookable_service_id) REFERENCES bookable_service (shop_id, id),
    FOREIGN KEY (shop_id, retired_by) REFERENCES staff_user (shop_id, id),
    CHECK (num_nonnulls(knowledge_item_id, bookable_service_id) = 1)
);

-- The search form of a knowledge item. An embedding is a list of numbers (768 here) that
-- an embedding model computes from a text, placed so that texts with similar meaning get
-- nearby numbers. "What are your hours?" lands close to the hours fact even though the
-- words differ; finding the nearest rows is how the assistant looks facts up.
--
-- It lives in a side table because it is derived data: it can be deleted and computed
-- again, for example with a newer model, while the fact it belongs to is never edited.
CREATE TABLE embedding (
    id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id           uuid NOT NULL REFERENCES shop (id),
    -- Approved examples get embeddings too; that column arrives with their table.
    knowledge_item_id uuid NOT NULL,
    -- Numbers from different models can't be compared, so every row names its model.
    model             text NOT NULL CHECK (model <> ''),
    -- 768 numbers: the output size chosen for gemini-embedding-2 (PLAN.md decisions log).
    vector            vector(768) NOT NULL,
    created_at        timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (knowledge_item_id, model),
    FOREIGN KEY (shop_id, knowledge_item_id) REFERENCES knowledge_item (shop_id, id)
);
-- HNSW is an index built for "find the nearest vectors" without comparing against every
-- row. `vector_cosine_ops` means nearness is measured by the angle between two vectors,
-- the usual measure for text embeddings; queries use the matching `<=>` operator.
CREATE INDEX embedding_vector_idx ON embedding USING hnsw (vector vector_cosine_ops);

-- "The current version" is defined once, here, so every reader agrees: the highest
-- version of each key, unless that version has been retired. `in_effect` says whether
-- today falls inside its effective window.
--
-- security_invoker makes the view check row-level security as the user who queries it.
-- Without it a view runs with its owner's rights and would show every shop's rows.
CREATE VIEW current_knowledge_item WITH (security_invoker = true) AS
SELECT k.*,
       k.effective_from <= now() AND (k.effective_until IS NULL OR k.effective_until > now()) AS in_effect
FROM knowledge_item k
WHERE k.version = (SELECT max(v.version) FROM knowledge_item v
                   WHERE v.shop_id = k.shop_id AND v.item_key = k.item_key)
  AND NOT EXISTS (SELECT 1 FROM retirement r
                  WHERE r.shop_id = k.shop_id AND r.knowledge_item_id = k.id);

CREATE VIEW current_bookable_service WITH (security_invoker = true) AS
SELECT s.*
FROM bookable_service s
WHERE s.version = (SELECT max(v.version) FROM bookable_service v
                   WHERE v.shop_id = s.shop_id AND v.service_key = s.service_key)
  AND NOT EXISTS (SELECT 1 FROM retirement r
                  WHERE r.shop_id = s.shop_id AND r.bookable_service_id = s.id);

-- migrate:down

DROP VIEW current_bookable_service;
DROP VIEW current_knowledge_item;
DROP TABLE embedding;
DROP TABLE retirement;
DROP TABLE style_profile;
DROP TABLE bookable_service;
DROP TABLE knowledge_item;
