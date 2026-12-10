"""Knowledge items, bookable services, the style profile, retirement and embeddings (doc 02)."""

from uuid import UUID

import psycopg
import pytest
from psycopg import errors

from tests.integration.factory import Factory, rejected


def current_items(conn: psycopg.Connection, shop: UUID) -> dict[str, tuple[int, bool]]:
    """What the assistant would see: key -> (version, in_effect)."""
    rows = conn.execute(
        "SELECT item_key, version, in_effect FROM current_knowledge_item WHERE shop_id = %s", [shop]
    )
    return {key: (version, in_effect) for key, version, in_effect in rows}


def unit_vector(position: int) -> str:
    """A 768-number vector pointing along one axis, in pgvector's text form."""
    return "[" + ",".join("1" if i == position else "0" for i in range(768)) + "]"


# --- Versions and retirement ---


def test_a_change_is_a_new_version_and_the_highest_version_is_current(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    make.knowledge_item(shop, owner, item_key="hours", version=1)
    make.knowledge_item(shop, owner, item_key="hours", version=2, text="Open Saturdays too.")

    assert current_items(conn, shop) == {"hours": (2, True)}
    # Version 1 is still there: a reply that cited hours@1 can always be checked.
    kept = conn.execute(
        "SELECT count(*) FROM knowledge_item WHERE shop_id = %s AND item_key = 'hours'", [shop]
    ).fetchone()
    assert kept == (2,)


def test_a_version_number_is_used_once_per_key(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    make.knowledge_item(shop, owner, item_key="hours", version=1)

    with rejected(conn, errors.UniqueViolation):
        make.knowledge_item(shop, owner, item_key="hours", version=1)


def test_retiring_withdraws_a_fact_and_a_new_version_brings_it_back(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    rebate = make.knowledge_item(shop, owner, item_key="rebate", version=1)
    make.insert("retirement", shop_id=shop, knowledge_item_id=rebate, retired_by=owner)

    assert current_items(conn, shop) == {}

    make.knowledge_item(shop, owner, item_key="rebate", version=2)
    assert current_items(conn, shop) == {"rebate": (2, True)}


def test_a_fact_approved_for_later_is_current_but_not_yet_in_effect(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    make.knowledge_item(shop, owner, item_key="price", effective_from="2999-01-01T00:00:00Z")

    assert current_items(conn, shop) == {"price": (1, False)}


def test_a_retirement_names_exactly_one_item_or_service_once(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    item = make.knowledge_item(shop, owner)
    service = make.bookable_service(shop, owner)
    make.insert("retirement", shop_id=shop, knowledge_item_id=item, retired_by=owner)

    with rejected(conn, errors.CheckViolation):
        make.insert("retirement", shop_id=shop, retired_by=owner)
    with rejected(conn, errors.CheckViolation):
        make.insert(
            "retirement",
            shop_id=shop,
            knowledge_item_id=make.knowledge_item(shop, owner),
            bookable_service_id=service,
            retired_by=owner,
        )
    with rejected(conn, errors.UniqueViolation):
        make.insert("retirement", shop_id=shop, knowledge_item_id=item, retired_by=owner)


# --- Bookable services ---


def test_a_retired_service_is_no_longer_bookable(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    make.bookable_service(shop, owner, service_key="tune-up", version=1, price_cents=8900)
    make.bookable_service(shop, owner, service_key="tune-up", version=2, price_cents=9900)
    old = make.bookable_service(shop, owner, service_key="duct-cleaning")
    make.insert("retirement", shop_id=shop, bookable_service_id=old, retired_by=owner)

    rows = conn.execute(
        "SELECT service_key, version, price_cents, arrival_window_minutes"
        " FROM current_bookable_service WHERE shop_id = %s",
        [shop],
    ).fetchall()
    # The newer price wins, and the promised arrival window defaults to two hours.
    assert rows == [("tune-up", 2, 9900, 120)]


@pytest.mark.parametrize("values", [{"price_cents": -1}, {"duration_minutes": 0}])
def test_a_service_needs_a_sensible_price_and_duration(
    conn: psycopg.Connection, make: Factory, values: dict[str, int]
) -> None:
    shop = make.shop()
    with rejected(conn, errors.CheckViolation):
        make.bookable_service(shop, make.staff_user(shop), **values)


# --- Style profile ---


def test_a_style_profile_lists_only_supported_languages(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    profile = {"shop_id": shop, "formality": "friendly", "approved_by": make.staff_user(shop)}
    make.insert("style_profile", version=1, languages=["en", "es"], **profile)

    with rejected(conn, errors.CheckViolation):
        make.insert("style_profile", version=2, languages=["en", "fr"], **profile)
    with rejected(conn, errors.CheckViolation):
        make.insert("style_profile", version=2, languages=[], **profile)
    with rejected(conn, errors.UniqueViolation):
        make.insert("style_profile", version=1, **profile)


# --- Embeddings ---


def test_the_nearest_embedding_finds_the_matching_fact(
    conn: psycopg.Connection, make: Factory
) -> None:
    shop = make.shop()
    owner = make.staff_user(shop)
    embedding = {"shop_id": shop, "model": "gemini-embedding-2"}
    hours = make.knowledge_item(shop, owner, item_key="hours")
    area = make.knowledge_item(shop, owner, item_key="service-area", topic="area")
    make.insert("embedding", knowledge_item_id=hours, vector=unit_vector(0), **embedding)
    make.insert("embedding", knowledge_item_id=area, vector=unit_vector(1), **embedding)

    # `<=>` is the cosine distance between two vectors: smaller means closer in meaning.
    nearest = conn.execute(
        """
        SELECT k.item_key
        FROM embedding e JOIN current_knowledge_item k ON k.id = e.knowledge_item_id
        WHERE e.shop_id = %s AND e.model = 'gemini-embedding-2'
        ORDER BY e.vector <=> %s::vector
        LIMIT 1
        """,
        [shop, unit_vector(1)],
    ).fetchone()
    assert nearest == ("service-area",)


def test_an_embedding_must_have_768_numbers(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    item = make.knowledge_item(shop, make.staff_user(shop))

    with rejected(conn, errors.DataException):
        make.insert("embedding", shop_id=shop, knowledge_item_id=item, model="m", vector="[1,0,0]")


def test_an_item_has_one_embedding_per_model(conn: psycopg.Connection, make: Factory) -> None:
    shop = make.shop()
    item = make.knowledge_item(shop, make.staff_user(shop))
    row = {"shop_id": shop, "knowledge_item_id": item, "vector": unit_vector(0)}
    make.insert("embedding", model="gemini-embedding-2", **row)
    make.insert("embedding", model="a-newer-model", **row)  # re-embedding: fine

    with rejected(conn, errors.UniqueViolation):
        make.insert("embedding", model="gemini-embedding-2", **row)
