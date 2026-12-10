"""Rules every table must follow, checked against the database's own catalog.

These tests look at all tables, not a fixed list, so a table added by a later migration
can't skip the tenant rules (CLAUDE.md rule 8).
"""

import psycopg

# Tables that are not owned by a shop. `shop` is the tenant itself.
NOT_TENANT_TABLES = {"shop", "schema_migrations"}

# Tables whose shop may be empty: an inbound event arrives before it is routed to a shop,
# and some jobs belong to no single shop (doc 02).
SHOP_OPTIONAL_TABLES = {"inbound_event", "job"}


def column(conn: psycopg.Connection, query: str) -> set[str]:
    return {row[0] for row in conn.execute(query)}


def all_tables(conn: psycopg.Connection) -> set[str]:
    return column(conn, "SELECT tablename FROM pg_tables WHERE schemaname = 'public'")


def tables_with_shop_id(conn: psycopg.Connection, nullable: str) -> set[str]:
    return column(
        conn,
        f"""
        SELECT c.table_name
        FROM information_schema.columns c
        JOIN information_schema.tables t USING (table_schema, table_name)
        WHERE c.table_schema = 'public' AND t.table_type = 'BASE TABLE'
          AND c.column_name = 'shop_id' AND c.is_nullable = '{nullable}'
        """,
    )


def test_every_tenant_table_has_a_required_shop_id(conn: psycopg.Connection) -> None:
    must_have = all_tables(conn) - NOT_TENANT_TABLES - SHOP_OPTIONAL_TABLES
    assert must_have - tables_with_shop_id(conn, "NO") == set()


def test_only_the_listed_tables_may_have_an_empty_shop(conn: psycopg.Connection) -> None:
    assert tables_with_shop_id(conn, "YES") == SHOP_OPTIONAL_TABLES


def test_every_tenant_table_can_be_referenced_together_with_its_shop(
    conn: psycopg.Connection,
) -> None:
    # `unique (shop_id, id)` is what a child table's two-column foreign key points at.
    with_key = column(
        conn,
        """
        SELECT c.conrelid::regclass::text
        FROM pg_constraint c
        WHERE c.contype = 'u'
          AND (SELECT array_agg(a.attname::text ORDER BY a.attname)
               FROM pg_attribute a
               WHERE a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)) = ARRAY['id', 'shop_id']
        """,
    )
    assert all_tables(conn) - NOT_TENANT_TABLES - with_key == set()


def test_every_foreign_key_stays_inside_one_shop(conn: psycopg.Connection) -> None:
    # Apart from the link to `shop` itself, every foreign key must carry shop_id, so a row
    # can only point at rows of its own shop.
    without_shop = column(
        conn,
        """
        SELECT c.conrelid::regclass::text || '.' || c.conname
        FROM pg_constraint c
        WHERE c.contype = 'f'
          AND c.connamespace = 'public'::regnamespace
          AND c.confrelid <> 'shop'::regclass
          AND NOT EXISTS (
              SELECT 1 FROM pg_attribute a
              WHERE a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
                AND a.attname = 'shop_id')
        """,
    )
    assert without_shop == set()


def test_every_view_checks_row_level_security_as_its_caller(conn: psycopg.Connection) -> None:
    # A view normally runs with its owner's rights, which would show every shop's rows.
    # `security_invoker = true` makes it apply the rules of whoever queries it.
    unsafe = column(
        conn,
        """
        SELECT c.relname FROM pg_class c
        WHERE c.relkind = 'v' AND c.relnamespace = 'public'::regnamespace
          AND NOT coalesce(c.reloptions @> ARRAY['security_invoker=true'], false)
        """,
    )
    assert unsafe == set()
