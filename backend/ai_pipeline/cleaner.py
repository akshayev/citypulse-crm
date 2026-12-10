"""
CityPulse CRM — Medallion Data Cleaner (Silver Layer)
Source: 01-System-Architecture.md, 12-Features-Roadmap.md

Python logic that:
1. Sanitizes scraped data from Bronze layer
2. Normalizes strings
3. Aggressively filters out DNC (Do Not Contact) leads
4. Inserts safe data into cleaned_shops (Silver layer)
"""

import logging
from pydantic import ValidationError
from backend.database.supabase_client import get_supabase_client
from backend.database.dlq import push_to_dlq
from backend.ai_pipeline.contracts import CleanedShop
from backend.scraper.normalize import business_domain, item_types, normalize_phone

logger = logging.getLogger(__name__)


# Shared with the scraper's pre-filter so both compare the same values.
_normalize_phone = normalize_phone
# Shared hosts (instagram.com, wa.link…) are never used for DNC matching.
_extract_domain = business_domain


async def _check_dnc(
    phone: str | None, website: str | None, place_id: str | None = None
) -> bool:
    """
    Check if a lead matches any entry in the DNC registry.
    Returns True if the lead should be BLOCKED (is on DNC list).
    Source: 03-Security-and-Compliance.md
    """
    db = get_supabase_client()
    import asyncio

    if place_id:
        result = await asyncio.to_thread(
            db.table("dnc_registry").select("id").eq("place_id", place_id).execute
        )
        if result.data:
            logger.info(f"DNC BLOCK: place_id {place_id} is on blocklist")
            return True

    if phone:
        normalized = _normalize_phone(phone)
        if normalized:
            result = await asyncio.to_thread(
                db.table("dnc_registry").select("id").eq("phone", normalized).execute
            )
            if result.data:
                logger.info(f"DNC BLOCK: Phone {normalized} is on blocklist")
                return True

    if website:
        domain = _extract_domain(website)
        if domain:
            result = await asyncio.to_thread(
                db.table("dnc_registry")
                .select("id")
                .eq("website_domain", domain)
                .execute
            )
            if result.data:
                logger.info(f"DNC BLOCK: Domain {domain} is on blocklist")
                return True

    return False


# raw_scrapes.source -> cleaned_shops.source (where a business was found).
_SOURCES = {
    "serpapi": "google_maps",
    "selenium_fallback": "google_maps_browser",
    "duplicate_review": "duplicate_review",
}


async def clean_raw_scrape(
    scrape_id: str, *, run_id: str | None = None, push_to_dlq_on_error: bool = True
) -> dict:
    """
    Process a Bronze layer raw scrape into Silver layer cleaned_shops.

    1. Fetch raw JSON from raw_scrapes
    2. Extract key fields
    3. Cross-check DNC registry
    4. Insert safe records into cleaned_shops

    push_to_dlq_on_error: True on the first attempt; the DLQ worker passes False
    on retries so it does not create duplicate DLQ rows.
    """
    db = get_supabase_client()
    import asyncio

    try:
        # Fetch the raw scrape
        result = await asyncio.to_thread(
            db.table("raw_scrapes").select("*").eq("id", scrape_id).execute
        )

        if not result.data:
            raise ValueError(f"Raw scrape not found: {scrape_id}")

        raw = result.data[0]
        raw_data = raw["raw_data"]
        city = raw.get("city", "")
        niche = raw.get("niche", "")
        source = _SOURCES.get(raw.get("source") or "serpapi", "google_maps")
        first_seen_by = raw.get("created_by")

        local_results = raw_data.get("local_results", [])
        cleaned_count = 0
        blocked_count = 0
        skipped_count = 0
        dq_failed_count = 0

        for item in local_results:
            try:
                # Extract key fields from SerpApi/Selenium response
                place_id = (
                    item.get("place_id") or item.get("data_id") or item.get("data_cid")
                )

                if not place_id:
                    skipped_count += 1
                    continue

                shop_name = item.get("title", "Unknown Business")
                phone = item.get("phone")
                website = item.get("website") or item.get("link")
                address = item.get("address")
                rating = item.get("rating")
                review_count = item.get("reviews", 0)

                # Extract GPS coordinates
                gps = item.get("gps_coordinates", {})
                lat = gps.get("latitude")
                lng = gps.get("longitude")

                # DNC cross-check (spec: 03-Security)
                is_blocked = await _check_dnc(phone, website, str(place_id))
                if is_blocked:
                    blocked_count += 1
                    continue

                # Normalize phone
                normalized_phone = _normalize_phone(phone)

                # Upsert into Silver layer (cleaned_shops)
                shop_data = {
                    "place_id": str(place_id),
                    "shop_name": shop_name.strip(),
                    "phone": normalized_phone,
                    "website": website,
                    "address": address,
                    "city": city,
                    "niche": niche,
                    "rating": float(rating) if rating else None,
                    "review_count": int(review_count) if review_count else 0,
                    "is_active": True,
                    "raw_scrape_id": scrape_id,
                    "thumbnail_url": item.get("thumbnail"),
                    "serpapi_thumbnail": item.get("serpapi_thumbnail"),
                    "data_cid": (
                        str(item["data_cid"]) if item.get("data_cid") else None
                    ),
                    "website_domain": business_domain(website),
                    "google_types": item_types(item),
                }
                if run_id:
                    shop_data["first_seen_run_id"] = run_id
                # Kept only the first time (a database trigger guards them).
                shop_data["source"] = source
                if first_seen_by:
                    shop_data["first_seen_by"] = first_seen_by

                # Add lat_lng as PostgreSQL POINT if available
                if lat and lng:
                    shop_data["lat_lng"] = f"({lat},{lng})"

                # Silver DQ gate: validate the row against the write contract.
                # A failing row is quarantined (counted + skipped), never written,
                # so bad data cannot reach the Gold/serving layer.
                try:
                    CleanedShop(**shop_data)
                except ValidationError as ve:
                    dq_failed_count += 1
                    logger.warning(
                        f"DQ reject (Silver) place_id={shop_data.get('place_id')}: "
                        f"{ve.errors(include_url=False)}"
                    )
                    continue

                await asyncio.to_thread(
                    db.table("cleaned_shops")
                    .upsert(shop_data, on_conflict="place_id")
                    .execute
                )

                cleaned_count += 1

            except Exception as e:
                logger.warning(f"Failed to clean item: {e}")
                skipped_count += 1
                continue

        # DQ gate: warn if the Silver contract pass-rate is poor. "Attempted"
        # = rows that had an id and passed DNC (i.e. were candidates to write).
        attempted = cleaned_count + dq_failed_count
        pass_rate = (cleaned_count / attempted) if attempted else 1.0
        if attempted and pass_rate < 0.8:
            logger.warning(
                f"DQ gate: Silver pass-rate {pass_rate:.0%} below 80% "
                f"({dq_failed_count}/{attempted} rejected, scrape_id: {scrape_id})"
            )

        logger.info(
            f"Silver layer: Cleaned {cleaned_count}, "
            f"Blocked by DNC: {blocked_count}, "
            f"DQ-rejected: {dq_failed_count}, "
            f"Skipped: {skipped_count} "
            f"(scrape_id: {scrape_id})"
        )

        return {
            "status": "success",
            "scrape_id": scrape_id,
            "cleaned": cleaned_count,
            "blocked": blocked_count,
            "dq_failed": dq_failed_count,
            "dq_pass_rate": round(pass_rate, 3),
            "skipped": skipped_count,
        }

    except Exception as e:
        error_msg = f"Silver cleaning failed for scrape {scrape_id}: {str(e)}"
        logger.error(error_msg)

        if push_to_dlq_on_error:
            await push_to_dlq(
                task_type="clean",
                # run_id lets the retry carry the same run on to scoring (B3).
                payload={"scrape_id": scrape_id, "run_id": run_id},
                error_message=error_msg,
            )

        return {"status": "error", "error": error_msg, "dlq": push_to_dlq_on_error}
