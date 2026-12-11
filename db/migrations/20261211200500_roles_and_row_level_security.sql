-- migrate:up

-- Database roles and row-level security (doc 02 "Database roles and row-level security";
-- CLAUDE.md rule 8).
--
-- Two layers decide what a query may touch:
--   1. Privileges (GRANT): which tables a role may read or change at all.
--   2. Row-level security (RLS): of the rows in a table it may use, which ones it sees.
--      A policy is a condition Postgres adds to every query on the table. Here the
--      condition is "the row's shop is the shop this transaction is working for".
--
-- The application code does not have to remember a `WHERE shop_id = ...`. If it forgets,
-- the database still returns only the right shop's rows.
--
-- How a request uses this (wired into the application in a later item):
--   BEGIN;
--   SET LOCAL ROLE app_tenant;                       -- drop to the tenant role
--   SELECT set_config('app.shop_id', '<uuid>', true); -- name the shop, for this transaction
--   ... queries ...
--   COMMIT;
-- With no shop named, every policy compares against nothing and the transaction sees no
-- rows: a missing step fails closed.

-- Roles belong to the whole database server, not to one database, and the development
-- and test databases share a server. So each role is created only if it is missing.
-- NOLOGIN: nobody signs in as these roles; a service's login switches into one.
DO $$
DECLARE
    role_name text;
BEGIN
    FOREACH role_name IN ARRAY ARRAY['app_tenant', 'ingest_writer', 'queue_runner',
                                     'operator_ro', 'retention', 'migrator']
    LOOP
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', role_name);
        END IF;
    END LOOP;
END
$$;

GRANT USAGE ON SCHEMA public TO app_tenant, ingest_writer, queue_runner, operator_ro, retention;
-- Schema changes only: migrator may create and alter objects but is given no data.
GRANT USAGE, CREATE ON SCHEMA public TO migrator;

-- The shop the current transaction works for, or nothing if none was named.
CREATE FUNCTION current_shop_id() RETURNS uuid
    LANGUAGE sql STABLE
    RETURN nullif(current_setting('app.shop_id', true), '')::uuid;

-- Puts one tenant table under the rules. Every later migration that adds a table with a
-- shop_id calls this once; a test fails if one is missed.
--   * ENABLE turns row-level security on. FORCE applies it to the table's owner as well,
--     who would otherwise be exempt.
--   * The policy lets app_tenant see and write only rows of the current shop. USING
--     filters the rows a query can see; WITH CHECK refuses writing a row for another shop.
--   * insert_only tables get no UPDATE: their history can be added to, never rewritten.
--   * Nobody gets DELETE here. Rows are kept; the few exceptions are granted by name.
CREATE FUNCTION protect_tenant_table(tenant_table regclass, insert_only boolean DEFAULT false)
    RETURNS void
    LANGUAGE plpgsql
AS $$
BEGIN
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', tenant_table);
    EXECUTE format('ALTER TABLE %s FORCE ROW LEVEL SECURITY', tenant_table);
    -- (SELECT ...) lets Postgres work the shop out once per query, not once per row.
    EXECUTE format(
        'CREATE POLICY tenant_isolation ON %s FOR ALL TO app_tenant'
        ' USING (shop_id = (SELECT current_shop_id()))'
        ' WITH CHECK (shop_id = (SELECT current_shop_id()))',
        tenant_table);
    IF insert_only THEN
        EXECUTE format('GRANT SELECT, INSERT ON %s TO app_tenant', tenant_table);
    ELSE
        EXECUTE format('GRANT SELECT, INSERT, UPDATE ON %s TO app_tenant', tenant_table);
    END IF;
END
$$;
-- Only the owner of the tables can run it anyway; no reason to offer it to everyone.
REVOKE EXECUTE ON FUNCTION protect_tenant_table(regclass, boolean) FROM PUBLIC;

-- Ordinary tenant tables.
SELECT protect_tenant_table(t) FROM unnest(ARRAY[
    'action', 'action_proposal', 'approval', 'approved_example', 'brief_subscription', 'call',
    'channel_config', 'channel_endpoint', 'chat_session', 'contact_point', 'conversation',
    'copilot_suggestion', 'customer', 'daily_brief', 'decision', 'draft', 'embedding',
    'form_submission', 'job_record', 'knowledge_draft', 'knowledge_gap', 'knowledge_import',
    'message', 'quote_link', 'restriction', 'site', 'staff_user', 'task', 'tool_call', 'turn'
]::regclass[]) AS t;

-- Insert-only tables (doc 02 constraints; CLAUDE.md rule 9): consents, versions of
-- policies, templates, knowledge and services, estimate revisions, retirements, money
-- entries and the audit log.
SELECT protect_tenant_table(t, insert_only => true) FROM unnest(ARRAY[
    'audit_event', 'bookable_service', 'consent', 'estimate_revision', 'financial_entry',
    'knowledge_item', 'policy_version', 'retirement', 'style_profile', 'system_template'
]::regclass[]) AS t;

-- Embeddings are derived data that gets rebuilt, so they are the one thing app_tenant may
-- delete.
GRANT DELETE ON embedding TO app_tenant;

GRANT SELECT ON current_knowledge_item, current_bookable_service TO app_tenant;

-- `shop` is the tenant itself: its own id plays the part of shop_id. A shop's staff can
-- read and change their shop's settings but can't create a shop; setting one up is an
-- operator task (W01).
ALTER TABLE shop ENABLE ROW LEVEL SECURITY;
ALTER TABLE shop FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON shop FOR ALL TO app_tenant
    USING (id = (SELECT current_shop_id()))
    WITH CHECK (id = (SELECT current_shop_id()));
GRANT SELECT, UPDATE ON shop TO app_tenant;

-- The two infrastructure tables. For app_tenant they behave like tenant tables: a shop's
-- handlers see that shop's events and jobs. Rows with no shop are invisible to it.
SELECT protect_tenant_table('inbound_event');
SELECT protect_tenant_table('job');

-- ingest_writer: the webhook, chat and form endpoints. It finds which shop an address
-- belongs to, stores the event and enqueues a job. It can read no tenant table.
GRANT SELECT ON channel_endpoint TO ingest_writer;
CREATE POLICY ingest_route ON channel_endpoint FOR SELECT TO ingest_writer USING (true);
-- It may read back only the columns that identify an event, never its payload. That is
-- what lets it notice a replayed webhook.
GRANT INSERT ON inbound_event TO ingest_writer;
GRANT SELECT (id, source, external_id, status) ON inbound_event TO ingest_writer;
CREATE POLICY ingest_store ON inbound_event FOR INSERT TO ingest_writer WITH CHECK (true);
CREATE POLICY ingest_dedupe ON inbound_event FOR SELECT TO ingest_writer USING (true);
GRANT INSERT ON job TO ingest_writer;
CREATE POLICY ingest_enqueue ON job FOR INSERT TO ingest_writer WITH CHECK (true);

-- queue_runner: the worker's poller. It claims jobs across all shops and nothing else.
-- A job's payload holds ids only. The handler then switches to app_tenant for that shop.
GRANT SELECT, UPDATE ON job TO queue_runner;
CREATE POLICY queue_claim ON job FOR ALL TO queue_runner USING (true) WITH CHECK (true);

-- operator_ro: the Logic Shades operator dashboard. For now it reads the two
-- infrastructure tables: queue depth and dead letters from `job`, feed health and
-- quarantined events from `inbound_event`, without the payload. The cross-shop views
-- over tenant tables arrive with the dashboard.
GRANT SELECT ON job TO operator_ro;
CREATE POLICY operator_read ON job FOR SELECT TO operator_ro USING (true);
GRANT SELECT (id, shop_id, source, external_id, received_at, status, processed_at, quarantine_reason)
    ON inbound_event TO operator_ro;
CREATE POLICY operator_read ON inbound_event FOR SELECT TO operator_ro USING (true);

-- retention: the nightly job that removes expired content (doc 02 "Retention and
-- deletion"). It works across shops, so it gets the narrowest rights that do the job:
-- it can read ids and dates to find what has expired, and it can blank a content column,
-- but it cannot read that content. Rights for customer deletion requests are added with
-- the retention job itself.
GRANT SELECT (id, shop_id, last_activity_at) ON conversation TO retention;
GRANT SELECT (id, shop_id, conversation_id, occurred_at), UPDATE (body) ON message TO retention;
GRANT SELECT (id, shop_id, submitted_at), UPDATE (fields) ON form_submission TO retention;
GRANT SELECT (id, shop_id, started_at), UPDATE (context_snapshot_ref) ON turn TO retention;
GRANT SELECT (id, shop_id, created_at), UPDATE (result) ON tool_call TO retention;
GRANT SELECT (id, shop_id, received_at), UPDATE (payload) ON inbound_event TO retention;
-- Every run is audited.
GRANT INSERT ON audit_event TO retention;
CREATE POLICY retention_read ON conversation FOR SELECT TO retention USING (true);
CREATE POLICY retention_redact ON message FOR ALL TO retention USING (true) WITH CHECK (true);
CREATE POLICY retention_redact ON form_submission FOR ALL TO retention USING (true) WITH CHECK (true);
CREATE POLICY retention_redact ON turn FOR ALL TO retention USING (true) WITH CHECK (true);
CREATE POLICY retention_redact ON tool_call FOR ALL TO retention USING (true) WITH CHECK (true);
CREATE POLICY retention_redact ON inbound_event FOR ALL TO retention USING (true) WITH CHECK (true);
CREATE POLICY retention_audit ON audit_event FOR INSERT TO retention WITH CHECK (true);

-- migrate:down

-- Take every policy off, switch row-level security off, and take back every privilege
-- the six roles hold in this database.
DO $$
DECLARE
    p record;
    t record;
BEGIN
    FOR p IN SELECT policyname, tablename FROM pg_policies WHERE schemaname = 'public'
    LOOP
        EXECUTE format('DROP POLICY %I ON %I', p.policyname, p.tablename);
    END LOOP;
    FOR t IN SELECT c.oid::regclass AS name FROM pg_class c
             WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' AND c.relrowsecurity
    LOOP
        EXECUTE format('ALTER TABLE %s NO FORCE ROW LEVEL SECURITY', t.name);
        EXECUTE format('ALTER TABLE %s DISABLE ROW LEVEL SECURITY', t.name);
    END LOOP;
END
$$;
REVOKE ALL ON ALL TABLES IN SCHEMA public
    FROM app_tenant, ingest_writer, queue_runner, operator_ro, retention, migrator;
REVOKE ALL ON SCHEMA public
    FROM app_tenant, ingest_writer, queue_runner, operator_ro, retention, migrator;
DROP FUNCTION protect_tenant_table(regclass, boolean);
DROP FUNCTION current_shop_id();
-- The roles themselves stay: they belong to the server and another database on it may
-- still use them.
