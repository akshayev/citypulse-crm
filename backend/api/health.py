"""Liveness and readiness probes (no authentication)."""

import asyncio
import logging
import time

from fastapi import APIRouter
from fastapi.responses import JSONResponse

from backend import scheduler
from backend.config import settings
from backend.database.supabase_client import get_supabase_client
from backend.pipeline import retry_worker, runner

logger = logging.getLogger(__name__)
router = APIRouter()


@router.get("/api/health")
async def health_check():
    """Liveness probe — process is up and serving (no external dependencies)."""
    return {"status": "healthy", "service": "citypulse-crm-backend"}


async def _db_ping() -> None:
    """Cheap round-trip to confirm the database is reachable."""
    db = get_supabase_client()
    await asyncio.to_thread(db.table("pipeline_runs").select("id").limit(1).execute)


@router.get("/api/health/ready")
async def readiness_check():
    """Readiness probe — only 'ready' when dependencies are healthy.

    Checks DB reachability and that the DLQ worker has beaten recently. Returns
    503 (so orchestrators stop routing traffic) when any check fails.
    """
    checks = {"db": False, "dlq_worker": False, "scheduler": False}

    try:
        await _db_ping()
        checks["db"] = True
    except Exception as e:  # noqa: BLE001 — readiness must never raise
        logger.warning(f"Readiness DB check failed: {e}")

    if retry_worker.last_beat is not None:
        age = time.monotonic() - retry_worker.last_beat
        checks["dlq_worker"] = age < settings.dlq_heartbeat_max_age_seconds

    # The scheduler beats every loop; while it runs a scheduled pipeline (up to
    # the pipeline's own timeouts, about 25 minutes) the beat pauses.
    if scheduler.last_beat is not None:
        age = time.monotonic() - scheduler.last_beat
        checks["scheduler"] = age < max(
            settings.dlq_heartbeat_max_age_seconds,
            runner.SCRAPE_TIMEOUT + runner.CLEAN_TIMEOUT + runner.SCORE_TIMEOUT + 120,
        )

    ready = all(checks.values())
    return JSONResponse(
        status_code=200 if ready else 503,
        content={"status": "ready" if ready else "not_ready", "checks": checks},
    )
