"""The full pipeline for one scrape run, with its run row kept up to date."""

import asyncio
import logging

import sentry_sdk

from backend.ai_pipeline.cleaner import clean_raw_scrape
from backend.ai_pipeline.scorer import score_batch_from_scrape
from backend.database.runs import _now, update_run
from backend.scraper.serpapi_client import scrape_google_maps

logger = logging.getLogger(__name__)

_PIPELINE_CONCURRENCY = 3  # max simultaneous full pipelines
_PIPELINE_SEMAPHORE = asyncio.Semaphore(_PIPELINE_CONCURRENCY)
_active_runs: set[str] = set()  # run_ids currently executing (for graceful shutdown)
SCRAPE_TIMEOUT = 300  # seconds (up to 8 SerpApi pages + a one-off area lookup)
CLEAN_TIMEOUT = 180
SCORE_TIMEOUT = 900  # batch scoring can be large (parallel chunks)


# Run-report fields returned by scrape_google_maps and stored on pipeline_runs.
REPORT_FIELDS = (
    "new_count",
    "existing_count",
    "rejected_count",
    "dnc_count",
    "duplicate_count",
    "possible_duplicate_count",
    "searches_used",
    "areas_used",
    "exhausted",
)


def run_message(result: dict, city: str, niche: str) -> str | None:
    """Plain-language note for the run (why it brought fewer than asked for)."""
    new = result.get("new_count", 0)
    target = result.get("target", 0)
    if result.get("budget_exhausted"):
        return (
            f"Monthly SerpApi search budget is used up — found {new} of {target} "
            "new businesses. It resets on the 1st."
        )
    if result.get("exhausted"):
        if new == 0:
            return (
                f"No new businesses left for '{niche}' in '{city}' (all areas "
                "checked). Try another niche or a nearby city."
            )
        return f"All areas of '{city}' checked — only {new} new businesses left."
    if new == 0:
        return (
            f"No new businesses this run for '{niche}' in '{city}' — everything "
            "found was already in the CRM. Run again to search further."
        )
    if new < target:
        return f"Found {new} of {target} new businesses (page limit for one run)."
    return None


async def run_full_pipeline(
    city: str,
    niche: str,
    run_id: str | None = None,
    target: int = 20,
    created_by: str | None = None,
):
    """
    Execute the full Medallion pipeline, updating the run row at each stage:
    1. Bronze: Scrape → raw_scrapes
    2. Silver: Clean → cleaned_shops
    3. Gold: Score → crm_leads
    """
    logger.info(f"Pipeline started: {niche} in {city} (run_id: {run_id})")

    # Bound concurrent pipelines; register the run for graceful-shutdown handling.
    await _PIPELINE_SEMAPHORE.acquire()
    if run_id:
        _active_runs.add(run_id)
    try:
        # Step 1: Bronze — Scrape
        await update_run(run_id, status="bronze")
        scrape_result = await asyncio.wait_for(
            scrape_google_maps(
                city=city,
                niche=niche,
                created_by=created_by,
                target=target,
                run_id=run_id,
            ),
            timeout=SCRAPE_TIMEOUT,
        )
        report = {k: scrape_result[k] for k in REPORT_FIELDS if k in scrape_result}
        message = run_message(scrape_result, city, niche)

        if scrape_result.get("status") == "no_new":
            # Not a failure: everything found is already known / blocked.
            await update_run(
                run_id,
                **report,
                bronze_count=0,
                message=message,
                status="done",
                finished_at=_now(),
            )
            logger.info(f"Pipeline done with no new businesses: {niche} in {city}")
            return

        if scrape_result.get("status") != "success":
            logger.error(f"Pipeline aborted at Bronze: {scrape_result}")
            if scrape_result.get("status") == "no_results":
                reason = (
                    f"No businesses found for '{niche}' in '{city}'. "
                    "Try a nearby city or a different niche."
                )
            else:
                reason = str(scrape_result.get("error", "scrape failed"))
            await update_run(
                run_id,
                status="failed",
                error=reason[:500],
                finished_at=_now(),
            )
            return

        scrape_id = scrape_result["scrape_id"]
        logger.info(f"Bronze complete: {scrape_result['count']} results")

        # Step 2: Silver — Clean
        await update_run(
            run_id,
            **report,
            message=message,
            bronze_count=scrape_result.get("count", 0),
            status="silver",
        )
        clean_result = await asyncio.wait_for(
            clean_raw_scrape(scrape_id=scrape_id, run_id=run_id),
            timeout=CLEAN_TIMEOUT,
        )
        clean_result = clean_result or {}

        if clean_result.get("status") != "success":
            logger.error(f"Pipeline aborted at Silver: {clean_result}")
            await update_run(
                run_id,
                status="failed",
                error=str(clean_result.get("error", "clean failed"))[:500],
                finished_at=_now(),
            )
            return

        logger.info(
            f"Silver complete: {clean_result['cleaned']} cleaned, {clean_result['blocked']} blocked"
        )

        # Step 3: Gold — Score with AI
        await update_run(
            run_id,
            silver_count=clean_result.get("cleaned", 0),
            blocked_count=clean_result.get("blocked", 0),
            dq_failed=clean_result.get("dq_failed", 0),
            status="gold",
        )
        score_result = await asyncio.wait_for(
            score_batch_from_scrape(scrape_id=scrape_id), timeout=SCORE_TIMEOUT
        )

        logger.info(
            f"Gold complete: {score_result.get('scored', 0)} scored, "
            f"{score_result.get('errors', 0)} errors"
        )

        await update_run(
            run_id,
            gold_count=score_result.get("scored", 0),
            gemini_calls=score_result.get("gemini_calls", 0),
            groq_calls=score_result.get("groq_calls", 0),
            llm_cost_usd=score_result.get("llm_cost_usd", 0),
            status="done",
            finished_at=_now(),
        )
        logger.info(f"✅ Pipeline complete: {niche} in {city} (run_id: {run_id})")

    except Exception as e:
        logger.error(f"Pipeline crashed (run_id: {run_id}): {e}")
        # Report to Sentry (no-op if unconfigured) with run context so the
        # failing pipeline is distinguishable from request-path errors.
        with sentry_sdk.new_scope() as scope:
            scope.set_tag("component", "pipeline")
            scope.set_tag("run_id", run_id or "unknown")
            sentry_sdk.capture_exception(e)
        await update_run(
            run_id, status="failed", error=str(e)[:500], finished_at=_now()
        )
    finally:
        if run_id:
            _active_runs.discard(run_id)
        _PIPELINE_SEMAPHORE.release()


async def mark_interrupted_runs() -> None:
    """On shutdown, fail in-flight runs so the UI does not show them stuck."""
    for rid in list(_active_runs):
        try:
            await update_run(
                rid,
                status="failed",
                error="Backend restarted; run interrupted.",
                finished_at=_now(),
            )
        except Exception:
            pass
