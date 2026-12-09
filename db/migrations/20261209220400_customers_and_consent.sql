-- migrate:up

-- Core tables, part 2 of 5: customers, how to reach them, and their permission (doc 02).

-- A household or decision-maker. Every new contact starts as a provisional customer, so a
-- conversation always has a customer to belong to. Verifying identity may show the person
-- is already on file; the provisional row is then merged into the real one.
CREATE TABLE customer (
    id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id        uuid NOT NULL REFERENCES shop (id),
    -- Unknown until the customer gives a name.
    display_name   text,
    is_provisional boolean NOT NULL DEFAULT true,
    verified_at    timestamptz,
    -- Set when this provisional customer was merged into another; the merge is audited.
    merged_into_id uuid,
    created_at     timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, merged_into_id) REFERENCES customer (shop_id, id),
    CHECK (merged_into_id <> id)
);

-- One way to reach a customer: a phone number, an email address, a web-chat session or a
-- marketplace account. The same phone number may sit on several customers (a shared
-- family phone), so it is unique per customer, not per shop: customers are never merged
-- on a shared phone alone.
CREATE TABLE contact_point (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id     uuid NOT NULL REFERENCES shop (id),
    customer_id uuid NOT NULL,
    kind        contact_point_kind NOT NULL,
    -- For kind 'platform_id': which marketplace the account is on.
    platform    text CHECK (platform IN ('thumbtack', 'angi')),
    value       text NOT NULL CHECK (value <> ''),
    -- Set once the customer is shown to control it: a reply from the number, or a
    -- one-time code.
    verified_at timestamptz,
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    UNIQUE (shop_id, customer_id, kind, value),
    FOREIGN KEY (shop_id, customer_id) REFERENCES customer (shop_id, id),
    CHECK ((kind = 'platform_id') = (platform IS NOT NULL))
);
-- Finding who a number or address belongs to when a message arrives.
CREATE INDEX contact_point_lookup_idx ON contact_point (shop_id, kind, value);

-- A service address.
CREATE TABLE site (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id         uuid NOT NULL REFERENCES shop (id),
    customer_id     uuid NOT NULL,
    address_line1   text NOT NULL CHECK (address_line1 <> ''),
    address_line2   text,
    city            text,
    region          text,
    postal_code     text,
    -- Empty means not checked yet, which the rules treat as "hold", never as "yes".
    in_service_area boolean,
    created_at      timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, customer_id) REFERENCES customer (shop_id, id)
);
CREATE INDEX site_customer_idx ON site (shop_id, customer_id);

-- Permission to contact someone for a purpose, with the evidence. Insert-only: a customer
-- withdrawing permission is a new 'revoke' row pointing at the grant, never an edit, so
-- the history of what was allowed and when can always be shown.
CREATE TABLE consent (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    shop_id          uuid NOT NULL REFERENCES shop (id),
    contact_point_id uuid NOT NULL,
    purpose          consent_purpose NOT NULL,
    channel          channel NOT NULL,
    kind             text NOT NULL CHECK (kind IN ('grant', 'revoke')),
    -- The grant row a revoke withdraws.
    revokes_id       uuid,
    -- 'sms' covers a texted START, which BR55 records as consent to get replies by text.
    source           text NOT NULL CHECK (source IN ('form', 'chat', 'verbal', 'import', 'sms')),
    -- Which consent wording the customer saw.
    wording_version  text NOT NULL CHECK (wording_version <> ''),
    -- Time, IP address and page, as far as the source provides them.
    evidence         jsonb NOT NULL DEFAULT '{}',
    -- Staff member who recorded a verbal consent.
    recorded_by      uuid,
    created_at       timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, id),
    FOREIGN KEY (shop_id, contact_point_id) REFERENCES contact_point (shop_id, id),
    FOREIGN KEY (shop_id, revokes_id) REFERENCES consent (shop_id, id),
    FOREIGN KEY (shop_id, recorded_by) REFERENCES staff_user (shop_id, id),
    CHECK ((kind = 'revoke') = (revokes_id IS NOT NULL))
);
CREATE INDEX consent_contact_point_idx ON consent (shop_id, contact_point_id, purpose);

-- migrate:down

DROP TABLE consent;
DROP TABLE site;
DROP TABLE contact_point;
DROP TABLE customer;
