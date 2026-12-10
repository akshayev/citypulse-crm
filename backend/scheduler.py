"""
CityPulse CRM — scheduled scrapes (Phase 8).

Every SCHEDULE_INTERVAL_SECONDS the worker claims the schedules that are due
(claim_due_schedules moves each one's next run on in the same statement, so a
schedule never runs twice) and, for each:

  1. skips it when the backend was asleep for more than 6 hours past the time
     (running hours late would surprise people);
  2. skips it when fewer than SCHEDULE_BUDGET_RESERVE of the month's SerpApi
     searches are left, so manual scrapes still work;
  3. skips it when today's scrape-run limit is used up;
  4. otherwise runs the same pipeline as a manual scrape, recorded as
     trigger='schedule' and credited to whoever made the schedule.

Every outcome is a pipeline_runs row (skips too, with the reason) and a push
notification to the admins.

Once a day after 03:00 India time the same loop runs data retention
(run_retention in the database, Phase 9): raw scrape results go after 90 days,
run and retry logs after 180, and leads lost over a year ago lose their contact
details. team_settings.retention_last_run makes it once a day across restarts.
"""

import asyncio
import logging
import math
import time
from datetime import datetime
from typing import Awaitable, Callable
from zoneinfo import ZoneInfo

import sentry_sdk
from fastapi import HTTPException

from backend.config import settings
from backend.database.finops import check_and_increment_scraper_quota
from backend.database.runs import _now, create_run
from backend.database.scrape_state import get_serpapi_month_usage
from backend.database.supabase_client import get_supabase_client
from backend.notifications.push import notify_admins, schedule_message

logger = logging.getLogger(__name__)

IST = ZoneInfo("Asia/Kolkata")

# Liveness for the readiness probe (monotonic clock), refreshed every loop.
last_beat: float | None = None

# The pipeline runner: (city, niche, run_id, target) -> None. main.py passes
# _run_full_pipeline; tests pass a fake.
PipelineRunner = Callable[..., Awaitable[None]]


def _when(value: str | None) -> str:
    """'Wed 9:00 AM' in India time."""
    if not value:
        return "—"
    dt = datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone(IST)
    return dt.strftime("%a %-I:%M %p")


def budget_reserve() -> int:
    """Searches kept back from scheduled runs each month."""
    cap = settings.max_serpapi_searches_per_month
    return max(3, math.ceil(cap * settings.schedule_budget_reserve))


async def _claim(limit: int = 5) -> list[dict]:
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.rpc("claim_due_schedules", {"p_limit": limit}).execute
    )
    return result.data or []


async def _set_schedule_result(schedule_id: str, run_id: str | None, status: str):
    db = get_supabase_client()
    fields = {"last_status": status, "last_run_at": _now()}
    if run_id:
        fields["last_run_id"] = run_id
    await asyncio.to_thread(
        db.table("scrape_schedules").update(fields).eq("id", schedule_id).execute
    )


async def _run_status(run_id: str) -> dict:
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.table("pipeline_runs")
        .select("status, new_count, message, error")
        .eq("id", run_id)
        .limit(1)
        .execute
    )
    return (result.data or [{}])[0]


async def _skip(s: dict, reason: str) -> str | None:
    run_id = await create_run(
        s["city"],
        s["niche"],
        s.get("target") or 20,
        trigger="schedule",
        schedule_id=s["id"],
        created_by=s.get("created_by"),
        status="skipped",
        message=reason[:500],
        finished_at=_now(),
    )
    await _set_schedule_result(s["id"], run_id, "skipped")
    await notify_admins(
        schedule_message(
            "skipped", s["city"], s["niche"], detail=reason, schedule_id=s["id"]
        )
    )
    logger.info(f"Scheduled scrape skipped ({s['niche']} in {s['city']}): {reason}")
    return run_id


async def run_schedule(s: dict, run_pipeline: PipelineRunner) -> str:
    """Handle one claimed schedule. Returns done | failed | skipped."""
    if s.get("missed"):
        await _skip(
            s,
            f"Skipped: the backend was asleep at {_when(s.get('due_at'))}. "
            f"Next run {_when(s.get('next_run_at'))}.",
        )
        return "skipped"

    cap = settings.max_serpapi_searches_per_month
    left = cap - await get_serpapi_month_usage()
    keep = budget_reserve()
    if left < keep:
        await _skip(
            s,
            f"Skipped: only {max(left, 0)} of {cap} searches left this month "
            f"(the last {keep} are kept for manual scrapes). Resets on the 1st.",
        )
        return "skipped"

    try:
        await check_and_increment_scraper_quota()
    except HTTPException:
        await _skip(
            s,
            f"Skipped: today's limit of {settings.max_scraper_runs_per_day} "
            "scrape runs is used up.",
        )
        return "skipped"

    target = s.get("target") or 20
    run_id = await create_run(
        s["city"],
        s["niche"],
        target,
        trigger="schedule",
        schedule_id=s["id"],
        created_by=s.get("created_by"),
    )
    await run_pipeline(
        city=s["city"],
        niche=s["niche"],
        run_id=run_id,
        target=target,
        created_by=s.get("created_by"),
    )
    run = await _run_status(run_id) if run_id else {}
    outcome = "done" if run.get("status") == "done" else "failed"
    await _set_schedule_result(s["id"], run_id, outcome)
    await notify_admins(
        schedule_message(
            outcome,
            s["city"],
            s["niche"],
            new_count=run.get("new_count") or 0,
            detail=(run.get("message") if outcome == "done" else run.get("error")),
            schedule_id=s["id"],
        )
    )
    return outcome


async def scheduler_tick(run_pipeline: PipelineRunner) -> list[str]:
    """Claim and handle what's due now. Returns the outcomes."""
    global last_beat
    outcomes = []
    for s in await _claim():
        last_beat = time.monotonic()
        try:
            outcomes.append(await run_schedule(s, run_pipeline))
        except Exception as e:  # noqa: BLE001 — one bad schedule must not stop the rest
            logger.error(f"Scheduled scrape crashed ({s.get('id')}): {e}")
            sentry_sdk.capture_exception(e)
            try:
                await _set_schedule_result(s["id"], None, "failed")
            except Exception:  # noqa: BLE001
                pass
            outcomes.append("failed")
    return outcomes


RETENTION_HOUR_IST = 3


async def _retention_last_run() -> datetime | None:
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.table("team_settings").select("retention_last_run").limit(1).execute
    )
    value = (result.data or [{}])[0].get("retention_last_run")
    return datetime.fromisoformat(value.replace("Z", "+00:00")) if value else None


def retention_due(last_run: datetime | None, now: datetime) -> bool:
    """True once per India-time day, from RETENTION_HOUR_IST onwards."""
    now_ist = now.astimezone(IST)
    if now_ist.hour < RETENTION_HOUR_IST:
        return False
    if last_run is None:
        return True
    return last_run.astimezone(IST).date() < now_ist.date()


async def retention_tick(now: datetime | None = None) -> dict | None:
    """Run data retention if today's run hasn't happened yet."""
    now = now or datetime.now(IST)
    if not retention_due(await _retention_last_run(), now):
        return None
    db = get_supabase_client()
    result = await asyncio.to_thread(db.rpc("run_retention", {}).execute)
    logger.info(f"Data retention ran: {result.data}")
    return result.data


async def scheduler_worker(run_pipeline: PipelineRunner) -> None:
    """Background loop started in the app lifespan."""
    global last_beat
    logger.info("Scrape scheduler running.")
    while True:
        last_beat = time.monotonic()
        try:
            await scheduler_tick(run_pipeline)
        except Exception as e:  # noqa: BLE001 — never let the loop die
            logger.error(f"scheduler tick failed: {e}")
            sentry_sdk.capture_exception(e)
        try:
            await retention_tick()
        except Exception as e:  # noqa: BLE001
            logger.error(f"retention tick failed: {e}")
            sentry_sdk.capture_exception(e)
        await asyncio.sleep(settings.schedule_interval_seconds)
