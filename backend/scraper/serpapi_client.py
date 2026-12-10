"""
CityPulse CRM — SerpApi Google Maps Scraper
Source: 01-System-Architecture.md, 12-Features-Roadmap.md

Scrapes Google Maps for local businesses. SerpApi is the SUPPORTED/primary
path; the headless Selenium fallback is best-effort only (see notes on
scrape_google_maps_selenium). Results are stored as raw JSON in the Bronze
layer (raw_scrapes table).
"""

import hashlib
import logging
import asyncio
import math
import shutil
from serpapi import GoogleSearch

from backend.config import settings
from backend.database.supabase_client import get_supabase_client
from backend.database.dlq import push_to_dlq
from backend.database.scrape_state import (
    classify_candidates,
    load_cursor,
    record_possible_duplicates,
    reserve_serpapi_search,
    save_cursor,
    tag_existing_leads,
)
from backend.retry import transient_retry
from backend.scraper.areas import get_city_areas
from backend.scraper.normalize import (
    business_domain,
    item_place_id,
    normalize_city,
    normalize_phone,
)

logger = logging.getLogger(__name__)


@transient_retry
def _serpapi_search(params: dict) -> dict:
    """SerpApi call with transient-error retries (call inside a thread)."""
    return GoogleSearch(params).get_dict()


_PAGE_SIZE = 20  # Google Maps results per SerpApi page
_MAX_START = 100  # SerpApi/Google stop paginating after ~120 results (start 0..100)
_MAX_PAGES_PER_RUN = 8

# SerpApi reports a genuinely empty search as an "error" string; that is a
# normal "no (more) results" outcome, not a failure.
_EMPTY_RESULT_MARKERS = ("hasn't returned any results", "no results")


_TRANSIENT_RETRY_DELAY = 3  # seconds


class SerpApiUnavailable(Exception):
    """SerpApi failed before returning a single page (key, network, outage)."""


def max_pages_for(target: int) -> int:
    """Page budget for a run: about 2 pages per 20 wanted, capped."""
    return max(1, min(math.ceil(target / _PAGE_SIZE) * 2, _MAX_PAGES_PER_RUN))


def build_query(niche: str, city: str, area: str = "") -> str:
    return f"{niche} in {area}, {city}" if area else f"{niche} in {city}"


def _candidate_payload(item: dict, pid: str) -> dict:
    gps = item.get("gps_coordinates") or {}
    return {
        "place_id": pid,
        "data_cid": str(item["data_cid"]) if item.get("data_cid") else None,
        "name": item.get("title") or "",
        "phone_norm": normalize_phone(item.get("phone")),
        "domain": business_domain(item.get("website")),
        "lat": gps.get("latitude"),
        "lng": gps.get("longitude"),
    }


class _RunState:
    """Accumulates one run's outcome across pages, areas and the backlog."""

    def __init__(self, city: str, niche: str, target: int, run_id: str | None):
        self.city = city
        self.niche = niche
        self.target = target
        self.run_id = run_id
        self.new_items: list[dict] = []
        self.overflow: list[dict] = []  # new beyond target → next run's backlog
        self.counts = {
            "existing": 0,
            "rejected": 0,
            "dnc": 0,
            "duplicate": 0,
            "possible_duplicate": 0,
        }
        self.verdicts: dict[str, str] = {}
        self.pages: list[dict] = []
        self.areas_used: list[str] = []
        self.searches_used = 0
        self.seen_ids: set[str] = set()
        self.seen_cids: set[str] = set()
        self.existing_ids: list[str] = []

    @property
    def done(self) -> bool:
        return len(self.new_items) >= self.target

    async def process(self, items: list[dict]) -> int:
        """Classify one batch of raw items; returns how many were new."""
        batch: list[tuple[dict, str, dict]] = []
        for item in items:
            pid = item_place_id(item)
            if not pid:
                continue
            cid = str(item["data_cid"]) if item.get("data_cid") else None
            if pid in self.seen_ids or (cid and cid in self.seen_cids):
                continue  # same business seen earlier in this run
            self.seen_ids.add(pid)
            if cid:
                self.seen_cids.add(cid)
            batch.append((item, pid, _candidate_payload(item, pid)))

        if not batch:
            return 0

        verdicts = await classify_candidates([p for _, _, p in batch])
        possible: list[dict] = []
        new_here = 0
        for item, pid, _ in batch:
            row = verdicts.get(pid) or {"verdict": "new"}
            verdict = row.get("verdict") or "new"
            self.verdicts[pid] = verdict
            if verdict == "new":
                new_here += 1
                if self.done:
                    self.overflow.append(item)
                else:
                    self.new_items.append(item)
                continue
            self.counts[verdict] = self.counts.get(verdict, 0) + 1
            if verdict == "existing" and row.get("match_place_id"):
                self.existing_ids.append(row["match_place_id"])
            elif verdict == "possible_duplicate":
                possible.append(
                    {
                        "place_id": pid,
                        "match_place_id": row.get("match_place_id"),
                        "item": item,
                        "city": self.city,
                        "niche": self.niche,
                        "run_id": self.run_id,
                        "similarity": row.get("similarity"),
                        "distance_m": row.get("distance_m"),
                    }
                )
        await record_possible_duplicates(possible)
        return new_here


async def _fetch_page(query: str, start: int) -> list[dict]:
    params = {
        "engine": "google_maps",
        "q": query,
        "type": "search",
        "start": start,
        "api_key": settings.serpapi_key,
    }
    for attempt in range(2):
        results = await asyncio.to_thread(_serpapi_search, params)
        error = str(results.get("error") or "")
        if not error:
            return results.get("local_results", []) or []
        if any(m in error.lower() for m in _EMPTY_RESULT_MARKERS):
            return []
        if attempt == 0 and "failed to retrieve" in error.lower():
            # SerpApi's intermittent upstream failure: one quick retry.
            await asyncio.sleep(_TRANSIENT_RETRY_DELAY)
            continue
        raise RuntimeError(f"SerpApi error: {error}")
    return []


async def _area_sequence(city: str):
    """'' (the whole city) first; the city's areas only once that is used up."""
    yield ""
    for area in await get_city_areas(city):
        yield area


async def _collect_new(state: _RunState) -> dict:
    """The fetch loop. Returns {'exhausted', 'budget_exhausted', 'page_limit'}."""
    city_norm = normalize_city(state.city)
    max_pages = max_pages_for(state.target)
    flags = {"exhausted": False, "budget_exhausted": False, "page_limit": False}

    # 1) Backlog from earlier runs: free (no search). Re-classified, since some
    #    may have been added or blocked in the meantime. It stays saved until
    #    the run's results are stored (finalize_backlog), so a failed run never
    #    loses it.
    base = await load_cursor(city_norm, state.niche, "")
    backlog = base.get("backlog") or []
    if backlog:
        await state.process(backlog)
        state.pages.append({"query": "backlog", "count": len(backlog)})

    # 2) Fetch pages, whole city first, then area by area.
    pages = 0
    all_exhausted = True
    async for area in _area_sequence(state.city):
        if state.done:
            all_exhausted = False
            break
        cur = base if area == "" else await load_cursor(city_norm, state.niche, area)
        while not cur["exhausted"] and not state.done:
            if pages >= max_pages:
                flags["page_limit"] = True
                break
            if not await reserve_serpapi_search():
                flags["budget_exhausted"] = True
                break
            state.searches_used += 1  # reserved = counted against the budget
            query = build_query(state.niche, state.city, area)
            start = cur["next_start"]
            try:
                items = await _fetch_page(query, start)
            except Exception as e:
                if pages == 0 and not state.new_items:
                    raise SerpApiUnavailable(str(e)) from e
                # Keep what was already found (backlog / earlier pages); the
                # cursor was not advanced, so the next run retries this page.
                logger.error(f"SerpApi failed mid-run on '{query}' @{start}: {e}")
                return {**flags, "exhausted": False}
            pages += 1
            if area and area not in state.areas_used:
                state.areas_used.append(area)
            new_here = await state.process(items)
            state.pages.append(
                {
                    "query": query,
                    "area": area,
                    "start": start,
                    "count": len(items),
                    "new": new_here,
                }
            )
            cur["next_start"] = start + _PAGE_SIZE
            cur["pages_fetched"] = cur.get("pages_fetched", 0) + 1
            if len(items) < _PAGE_SIZE or cur["next_start"] > _MAX_START:
                cur["exhausted"] = True
            await save_cursor(cur)

        if flags["page_limit"] or flags["budget_exhausted"]:
            all_exhausted = False
            break
        if not cur["exhausted"]:
            all_exhausted = False
            break

    flags["exhausted"] = all_exhausted and not state.done
    return flags


async def _finalize_backlog(state: _RunState) -> None:
    """After the run's results are stored: the backlog becomes this run's
    overflow (new businesses a page brought beyond the target)."""
    city_norm = normalize_city(state.city)
    base = await load_cursor(city_norm, state.niche, "")
    if (base.get("backlog") or []) or state.overflow:
        base["backlog"] = state.overflow
        await save_cursor(base)


async def scrape_google_maps(
    city: str,
    niche: str,
    created_by: str | None = None,
    *,
    target: int = 20,
    run_id: str | None = None,
    push_to_dlq_on_error: bool = True,
) -> dict:
    """
    Collect up to `target` businesses that are NEW to the CRM for city + niche.

    Each run continues from where the last stopped (scrape_cursors), skips
    businesses already known, rejected, on the DNC list or duplicates
    (classify_scrape_candidates), holds possible duplicates for review, and
    widens to the city's areas once the whole-city search is used up. Every
    SerpApi call is taken from the monthly budget first.

    Primary: SerpApi. Fallback (only if SerpApi fails before the first page):
    best-effort headless Selenium. The new businesses are stored as one Bronze
    row (raw_scrapes); the run report counts come back in the result.

    push_to_dlq_on_error: True on the first attempt; the DLQ worker passes False
    on retries so it does not create duplicate DLQ rows.
    """
    query = build_query(niche, city)
    state = _RunState(city, niche, target, run_id)
    source = "serpapi"

    try:
        if not settings.serpapi_key:
            raise SerpApiUnavailable("SERPAPI_KEY is not configured")
        logger.info(f"Starting SerpApi scrape: '{query}' (target {target} new)")
        flags = await _collect_new(state)
    except SerpApiUnavailable as e:
        source = "selenium_fallback"
        flags = {"exhausted": False, "budget_exhausted": False, "page_limit": False}
        try:
            if not settings.enable_selenium_fallback:
                # B18: no Chrome in the Docker image, so don't pretend.
                raise RuntimeError("fallback scraper is off")
            logger.error(f"SerpApi unavailable ({e}). Falling back to Selenium...")
            selenium_results = await scrape_google_maps_selenium(city, niche)
            items = selenium_results["raw_data"]["local_results"]
            await state.process(items)
            state.pages.append({"query": query, "source": source, "count": len(items)})
        except Exception as se:
            if settings.enable_selenium_fallback:
                error_msg = (
                    f"Scraping failed (both SerpApi and Selenium) for "
                    f"'{city}/{niche}': SerpApi: {e}; Selenium: {se}"
                )
            else:
                error_msg = (
                    f"Scraping failed for '{city}/{niche}': SerpApi is unavailable "
                    f"({e}); the fallback scraper is off."
                )
            logger.error(error_msg)
            if push_to_dlq_on_error:
                await push_to_dlq(
                    task_type="scrape",
                    payload={
                        "city": city,
                        "niche": niche,
                        "created_by": created_by,
                        "target": target,
                    },
                    error_message=error_msg,
                )
            return {"status": "error", "error": error_msg, "dlq": push_to_dlq_on_error}
    except Exception as e:
        error_msg = f"Scraping failed for '{city}/{niche}': {e}"
        logger.error(error_msg)
        if push_to_dlq_on_error:
            await push_to_dlq(
                task_type="scrape",
                payload={
                    "city": city,
                    "niche": niche,
                    "created_by": created_by,
                    "target": target,
                },
                error_message=error_msg,
            )
        return {"status": "error", "error": error_msg, "dlq": push_to_dlq_on_error}

    # Leads already in the CRM picked up this run's city/niche tags (B15).
    await tag_existing_leads(
        sorted(set(state.existing_ids)),
        [t for t in (niche.strip().lower(), city.strip().lower()) if t],
    )

    report = {
        "query": query,
        "target": target,
        "new_count": len(state.new_items),
        "existing_count": state.counts["existing"],
        "rejected_count": state.counts["rejected"],
        "dnc_count": state.counts["dnc"],
        "duplicate_count": state.counts["duplicate"],
        "possible_duplicate_count": state.counts["possible_duplicate"],
        "searches_used": state.searches_used,
        "areas_used": state.areas_used,
        "exhausted": flags["exhausted"],
        "budget_exhausted": flags["budget_exhausted"],
        "fetched": sum(p.get("count", 0) for p in state.pages),
        "source": source,
    }

    if not state.new_items:
        await _finalize_backlog(state)
        return {"status": "no_new", "count": 0, **report}

    raw_data = {
        "local_results": state.new_items,
        "pages": state.pages,
        "verdicts": state.verdicts,
        "source": source,
    }
    stored = await _store_and_return(raw_data, city, niche, created_by, source)
    await _finalize_backlog(state)
    return {**stored, **report}


def _synthetic_place_id(name: str, locality: str) -> str:
    """
    Stable synthetic id for Selenium-scraped businesses.

    Google Maps does not reliably expose a stable place_id in the results feed,
    and the Silver layer drops rows without a place_id. A deterministic hash of
    (name, locality) lets these rows flow through Silver/Gold and makes
    re-scraping the same business idempotent (it upserts the same row).
    """
    digest = hashlib.sha1(
        f"{name}|{locality}".strip().lower().encode("utf-8")
    ).hexdigest()
    return f"sel_{digest[:24]}"


async def scrape_google_maps_selenium(city: str, niche: str) -> dict:
    """
    Best-effort headless Selenium fallback for Google Maps.

    IMPORTANT — this is a brittle, best-effort fallback, not a supported path:
    - Google Maps' DOM/class names change often, so extraction may yield nothing.
      When it does, we return count=0 and the caller reports no_results; we never
      store a misleading "success" Bronze row with zero usable businesses.
    - It needs a real Chrome/Chromedriver and will NOT run on serverless web
      hosts (Vercel/Render web services). SerpApi is the supported scraper.
    """
    if not any(
        shutil.which(b)
        for b in (
            "google-chrome",
            "google-chrome-stable",
            "chromium",
            "chromium-browser",
        )
    ):
        # Render's web runtime has no Chrome (B18): fail fast with a clear reason.
        raise RuntimeError("Selenium fallback unavailable (no Chrome on this server)")

    # Imported here so the app (and its Docker image) never needs Selenium
    # unless the fallback is switched on.
    from selenium import webdriver
    from selenium.webdriver.chrome.options import Options
    from selenium.webdriver.chrome.service import Service
    from selenium.webdriver.common.by import By
    from selenium.webdriver.support import expected_conditions as EC
    from selenium.webdriver.support.ui import WebDriverWait
    from webdriver_manager.chrome import ChromeDriverManager

    query = f"{niche} in {city}"
    url = f"https://www.google.com/maps/search/{query.replace(' ', '+')}"

    logger.info(f"Starting best-effort Selenium fallback scrape: {url}")

    options = Options()
    options.add_argument("--headless=new")
    options.add_argument("--no-sandbox")
    options.add_argument("--disable-dev-shm-usage")
    options.add_argument("--disable-gpu")
    options.add_argument(
        "user-agent=Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    )

    def _run_selenium():
        results = []
        driver = webdriver.Chrome(
            service=Service(ChromeDriverManager().install()), options=options
        )
        try:
            driver.get(url)
            WebDriverWait(driver, 15).until(
                EC.presence_of_element_located((By.CSS_SELECTOR, "[role='feed']"))
            )

            # Result cards are the children of the results feed. The listing
            # link's aria-label carries the business name and is more stable
            # than the frequently-rotated CSS class names.
            cards = driver.find_elements(By.CSS_SELECTOR, "[role='feed'] > div")
            for card in cards[:20]:
                try:
                    link = card.find_element(By.CSS_SELECTOR, "a[href*='/maps/place/']")
                    name = (link.get_attribute("aria-label") or "").strip()
                    if not name:
                        continue

                    # Best-effort address (may be absent); never fabricate it.
                    address = None
                    spans = [
                        s.text.strip()
                        for s in card.find_elements(By.CSS_SELECTOR, "span")
                        if s.text.strip()
                    ]
                    if spans:
                        address = spans[-1]

                    results.append(
                        {
                            "place_id": _synthetic_place_id(name, city),
                            "title": name,
                            "address": address,
                            "type": niche,
                            "source": "selenium_fallback",
                        }
                    )
                except Exception:
                    continue
            return results
        finally:
            driver.quit()

    extracted = await asyncio.to_thread(_run_selenium)

    if not extracted:
        logger.warning(
            f"Selenium fallback extracted no usable results for '{query}'; "
            "returning no_results instead of an empty 'success'."
        )

    return {
        "count": len(extracted),
        "raw_data": {"local_results": extracted, "source": "selenium_fallback"},
    }


async def _store_and_return(
    raw_data: dict, city: str, niche: str, created_by: str | None, source: str
) -> dict:
    """Helper to store raw results in Bronze layer."""
    db = get_supabase_client()
    local_results = raw_data.get("local_results", [])

    insert_data = {"raw_data": raw_data, "city": city, "niche": niche, "source": source}
    if created_by:
        insert_data["created_by"] = created_by

    result = await asyncio.to_thread(
        db.table("raw_scrapes").insert(insert_data).execute
    )
    scrape_id = result.data[0]["id"]

    logger.info(
        f"Bronze layer: Stored {len(local_results)} raw results via {source} (scrape_id: {scrape_id})"
    )

    return {
        "status": "success",
        "scrape_id": scrape_id,
        "query": f"{niche} in {city}",
        "count": len(local_results),
        "raw_data": raw_data,
    }
