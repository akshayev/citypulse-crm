"""
CityPulse CRM — scrape state: cursors, SerpApi budget, candidate classification.

Thin async wrappers over Supabase so the scraper loop (serpapi_client) stays
pure logic and is easy to test with these functions mocked.
"""

import asyncio
import logging
from datetime import datetime, timedelta, timezone

from backend.config import settings
from backend.database.supabase_client import get_supabase_client

logger = logging.getLogger(__name__)


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _parse_ts(value) -> datetime | None:
    if not value:
        return None
    if isinstance(value, datetime):
        return value
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None


async def load_cursor(city_norm: str, niche: str, area: str = "") -> dict:
    """The cursor for (city, niche, area); a fresh one if none exists.

    An exhausted cursor older than SCRAPE_CURSOR_RESET_DAYS starts a new sweep
    from the first page, so businesses that opened since are found.
    """
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.table("scrape_cursors")
        .select("*")
        .eq("city_norm", city_norm)
        .eq("niche", niche)
        .eq("area", area)
        .limit(1)
        .execute
    )
    if result.data:
        cur = dict(result.data[0])
        started = _parse_ts(cur.get("started_at"))
        reset_after = timedelta(days=settings.scrape_cursor_reset_days)
        if cur.get("exhausted") and started and _now() - started > reset_after:
            logger.info(
                f"Cursor reset (older than {settings.scrape_cursor_reset_days}d): "
                f"{city_norm}/{niche}/{area or '-'}"
            )
            cur.update(next_start=0, exhausted=False, started_at=_now().isoformat())
        cur.setdefault("backlog", [])
        return cur
    return {
        "city_norm": city_norm,
        "niche": niche,
        "area": area,
        "next_start": 0,
        "exhausted": False,
        "pages_fetched": 0,
        "started_at": _now().isoformat(),
        "backlog": [],
    }


async def save_cursor(cur: dict) -> None:
    db = get_supabase_client()
    row = {
        "city_norm": cur["city_norm"],
        "niche": cur["niche"],
        "area": cur.get("area", ""),
        "next_start": cur.get("next_start", 0),
        "exhausted": bool(cur.get("exhausted")),
        "pages_fetched": cur.get("pages_fetched", 0),
        "started_at": cur.get("started_at") or _now().isoformat(),
        "last_run_at": _now().isoformat(),
        "backlog": cur.get("backlog", []),
    }
    await asyncio.to_thread(
        db.table("scrape_cursors")
        .upsert(row, on_conflict="city_norm,niche,area")
        .execute
    )


async def reserve_serpapi_search() -> bool:
    """Atomically take one search from the monthly SerpApi budget."""
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.rpc(
            "reserve_serpapi_search",
            {"max_month": settings.max_serpapi_searches_per_month},
        ).execute
    )
    data = result.data
    if isinstance(data, list):
        data = data[0] if data else False
        if isinstance(data, dict):
            data = next(iter(data.values()), False)
    return bool(data)


async def classify_candidates(candidates: list[dict]) -> dict[str, dict]:
    """Verdict per place_id: dnc | rejected | existing | duplicate |
    possible_duplicate | new (see classify_scrape_candidates in SQL)."""
    if not candidates:
        return {}
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.rpc(
            "classify_scrape_candidates",
            {
                "p": candidates,
                "p_similarity": settings.possible_dup_similarity,
                "p_distance_m": settings.possible_dup_distance_m,
            },
        ).execute
    )
    return {row["place_id"]: row for row in (result.data or [])}


async def record_possible_duplicates(rows: list[dict]) -> None:
    """Hold possible duplicates for admin review (never overwrite a reviewed one)."""
    if not rows:
        return
    db = get_supabase_client()
    try:
        await asyncio.to_thread(
            db.table("duplicate_candidates")
            .upsert(rows, on_conflict="place_id", ignore_duplicates=True)
            .execute
        )
    except Exception as e:  # noqa: BLE001 — review list is best-effort
        logger.warning(f"Could not record possible duplicates: {e}")


async def tag_existing_leads(place_ids: list[str], tags: list[str]) -> None:
    """Add this run's city/niche tags to leads already in the CRM (never overwrite)."""
    if not place_ids or not tags:
        return
    db = get_supabase_client()
    try:
        await asyncio.to_thread(
            db.rpc(
                "merge_lead_tags", {"p_place_ids": place_ids, "p_tags": tags}
            ).execute
        )
    except Exception as e:  # noqa: BLE001
        logger.warning(f"Could not tag existing leads: {e}")


async def get_serpapi_month_usage() -> int:
    """SerpApi searches used so far this (UTC) month."""
    db = get_supabase_client()
    first = _now().date().replace(day=1).isoformat()
    result = await asyncio.to_thread(
        db.table("daily_api_usage")
        .select("serpapi_searches")
        .gte("date", first)
        .execute
    )
    return sum((r.get("serpapi_searches") or 0) for r in (result.data or []))
