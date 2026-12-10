-- migrate:up

-- Pilot workflow tables, part 1 of 3: the channel-specific records behind a conversation
-- (doc 02): a web-chat session (W05), a contact-form submission (W06) and a phone call
-- (W11). Each one feeds the same `conversation`; these tables keep what is particular to
-- the channel.

-- One browser's chat with the shop. The widget gets a random token and keeps it in the
-- browser, so a returning visitor resumes the same session.
CREATE TABLE chat_session (
    id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id            uuid NOT NULL REFERENCES shop (id),
    conversation_id    uuid NOT NULL,
    -- Only a hash of the token is stored. A hash can't be turned back into the token, so
    -- someone who read this table still could not take over a visitor's chat.
    browser_token_hash text NOT NULL CHECK (browser_token_hash <> ''),
    -- What the bot check said when the chat started (BR17).
    bot_check_result   text NOT NULL CHECK (bot_check_result <> ''),
    -- Idle after 30 minutes without activity, closed after 24 hours idle.
    state              text NOT NULL DEFAULT 'active' CHECK (state IN ('active', 'idle', 'closed')),
    started_at         timestamptz NOT NULL DEFAULT now(),
    last_seen_at       timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (browser_token_hash),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id)
);
CREATE INDEX chat_session_conversation_idx ON chat_session (shop_id, conversation_id);

-- One post of the shop's contact form.
CREATE TABLE form_submission (
    id                      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id                 uuid NOT NULL REFERENCES shop (id),
    -- Empty for spam, which never becomes a conversation.
    conversation_id         uuid,
    -- What the visitor typed, masked. Removed after 24 months; the row stays.
    fields                  jsonb,
    page_url                text,
    -- The consent this submission gave, when the SMS box was ticked.
    consent_id              uuid,
    -- The exact checkbox wording the visitor saw, and its version (BR18).
    consent_wording         text,
    consent_wording_version text,
    spam_score              real,
    -- Set when this repeats an earlier submission from the same contact within 24 hours.
    duplicate_of_id         uuid,
    submitted_at            timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, conversation_id) REFERENCES conversation (shop_id, id),
    FOREIGN KEY (shop_id, consent_id) REFERENCES consent (shop_id, id),
    FOREIGN KEY (shop_id, duplicate_of_id) REFERENCES form_submission (shop_id, id),
    CHECK (duplicate_of_id <> id),
    CHECK ((consent_wording IS NULL) = (consent_wording_version IS NULL))
);
CREATE INDEX form_submission_conversation_idx ON form_submission (shop_id, conversation_id);

-- One phone call to the shop. A call can ring several phones in turn; each ring is a
-- "leg", and the provider reports them separately. All legs of one call share its
-- original call id, so the call is judged once, after the last leg: if any staff leg
-- connected, it was answered (W11).
CREATE TABLE call (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id          uuid NOT NULL REFERENCES shop (id),
    -- Empty when the caller's number is withheld.
    contact_point_id uuid,
    original_call_id text NOT NULL CHECK (original_call_id <> ''),
    legs             jsonb NOT NULL DEFAULT '[]',
    disposition      text NOT NULL DEFAULT 'ringing'
                     CHECK (disposition IN ('ringing', 'final_pending', 'answered', 'missed',
                                            'ambiguous', 'excluded')),
    -- Recording is a later feature; the column is here because doc 02 names it.
    recording_ref    text,
    started_at       timestamptz NOT NULL DEFAULT now(),
    ended_at         timestamptz,
    UNIQUE (shop_id, id),
    -- One row, and so one missed-call decision, per call however many legs arrive.
    UNIQUE (shop_id, original_call_id),
    FOREIGN KEY (shop_id, contact_point_id) REFERENCES contact_point (shop_id, id)
);
-- "Was this number texted about a missed call in the last 24 hours?" (BR27)
CREATE INDEX call_contact_point_idx ON call (shop_id, contact_point_id, started_at);

-- migrate:down

DROP TABLE call;
DROP TABLE form_submission;
DROP TABLE chat_session;
