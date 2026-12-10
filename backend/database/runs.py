"""
CityPulse CRM — Pipeline run tracking.

Records one row per scrape pipeline execution so the frontend can show live
job status and so we have run-level history for observability. All Supabase
calls are wrapped in asyncio.to_thread (the client is blocking).
"""

import asyncio
from datetime import datetime, timezone
from backend.database.supabase_client import get_supabase_client


async def create_run(
    city: str,
    niche: str,
    target: int = 20,
    *,
    trigger: str = "manual",
    schedule_id: str | None = None,
    created_by: str | None = None,
    status: str = "queued",
    **fields,
) -> str | None:
    """Create a run row; returns its id (or None if it couldn't be created).

    trigger: manual (Scrapes page), schedule (scheduler) or retry (DLQ).
    created_by: the admin who started it, or who owns the schedule (B16).
    """
    db = get_supabase_client()
    row = {
        "city": city,
        "niche": niche,
        "status": status,
        "target_count": target,
        "trigger": trigger,
        **fields,
    }
    if schedule_id:
        row["schedule_id"] = schedule_id
    if created_by:
        row["created_by"] = created_by
    result = await asyncio.to_thread(db.table("pipeline_runs").insert(row).execute)
    if result.data:
        return result.data[0]["id"]
    return None


async def update_run(run_id: str | None, **fields) -> None:
    """Patch a run row. No-op if run_id is None (run tracking is best-effort)."""
    if not run_id or not fields:
        return
    db = get_supabase_client()
    await asyncio.to_thread(
        db.table("pipeline_runs").update(fields).eq("id", run_id).execute
    )


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()
