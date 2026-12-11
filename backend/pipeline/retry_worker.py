"""Background worker for the dead-letter queue."""

import asyncio
import logging
import time

from backend.ai_pipeline.cleaner import clean_raw_scrape
from backend.ai_pipeline.scorer import score_batch_from_scrape, score_single_lead
from backend.database.dlq import (
    claim_due_tasks,
    mark_failed_retry,
    mark_failed_terminal,
    mark_resolved,
)
from backend.database.runs import _now, create_run, update_run
from backend.pipeline.runner import REPORT_FIELDS
from backend.scraper.serpapi_client import scrape_google_maps

logger = logging.getLogger(__name__)

# Liveness signal, refreshed each loop and read by the readiness probe to detect a
# stalled or crashed worker (monotonic clock).
last_beat: float | None = None


async def dlq_retry_worker():
    """Background worker that retries failed DLQ tasks with exponential backoff."""
    global last_beat
    while True:
        # Heartbeat each loop AND before each task so a busy worker grinding a
        # large backlog still signals liveness; the readiness probe only trips
        # 'not_ready' if a single task hangs (or the worker crashes) past the
        # staleness window — not merely because an iteration takes a while.
        last_beat = time.monotonic()
        try:
            # claim_dlq_tasks marks each task 'retrying' with a lease in the same
            # statement, so no task is run by two workers at once.
            pending = await claim_due_tasks()
            for task in pending:
                last_beat = time.monotonic()
                task_id = task["task_id"]
                task_type = task["task_type"]
                payload = task["payload"]

                logger.info(
                    f"DLQ retry: {task_type} (task_id: {task_id}, attempt: {task['retry_count'] + 1})"
                )

                try:
                    # Retries must NOT re-enqueue: pass push_to_dlq_on_error=False
                    # so the handler doesn't create a duplicate DLQ row. The
                    # worker is the single owner of retry bookkeeping below.
                    if task_type == "scrape":
                        result = await _retry_scrape_pipeline(payload)
                    elif task_type == "clean":
                        result = await _retry_clean_pipeline(payload)
                    elif task_type == "score":
                        result = await score_single_lead(
                            payload["place_id"], push_to_dlq_on_error=False
                        )
                    else:
                        await mark_failed_terminal(
                            task_id, f"Unknown task type: {task_type}"
                        )
                        continue

                    status = result.get("status")
                    if status == "success":
                        await mark_resolved(task_id)
                        logger.info(f"DLQ resolved: {task_id}")
                    elif status == "quota_exceeded":
                        # Terminal: retrying won't help until the daily quota
                        # resets; a fresh run should be triggered instead.
                        await mark_failed_terminal(
                            task_id, result.get("error", "quota exceeded")
                        )
                        logger.warning(f"DLQ terminal (quota): {task_id}")
                    else:
                        await mark_failed_retry(
                            task_id, result.get("error", "Unknown error")
                        )
                        logger.warning(
                            f"DLQ retry failed: {task_id} — {result.get('error')}"
                        )

                except Exception as e:
                    # Handler raised unexpectedly — reschedule with backoff.
                    await mark_failed_retry(task_id, str(e))
                    logger.warning(f"DLQ retry crashed: {task_id} — {e}")

        except Exception as e:
            logger.error(f"DLQ worker error: {e}")

        # Check DLQ every 60 seconds
        await asyncio.sleep(60)


async def _retry_scrape_pipeline(payload: dict) -> dict:
    """DLQ retry of a scrape that runs the WHOLE pipeline, not only Bronze.

    Retrying only the scrape left new businesses stranded in raw_scrapes while
    the cursor moved past them, so they were never cleaned, scored or offered
    again (B3). A tracked run row is created so the retry shows in Recent Jobs.
    """
    city, niche = payload["city"], payload["niche"]
    target = int(payload.get("target") or 20)
    created_by = payload.get("created_by")
    scrape = await scrape_google_maps(
        city=city,
        niche=niche,
        created_by=created_by,
        target=target,
        push_to_dlq_on_error=False,
    )
    status = scrape.get("status")
    if status == "no_new":
        return {"status": "success"}
    if status != "success":
        return scrape

    run_id = await create_run(
        city, niche, target, trigger="retry", created_by=created_by
    )
    report = {k: scrape[k] for k in REPORT_FIELDS if k in scrape}
    await update_run(
        run_id,
        **report,
        message="Automatic retry of a failed scrape.",
        bronze_count=scrape.get("count", 0),
        status="silver",
    )
    clean = await clean_raw_scrape(scrape_id=scrape["scrape_id"], run_id=run_id)
    if clean.get("status") != "success":
        await update_run(
            run_id,
            status="failed",
            error=str(clean.get("error"))[:500],
            finished_at=_now(),
        )
        # Clean has its own DLQ entry; the scrape itself succeeded.
        return {"status": "success"}
    await update_run(
        run_id,
        silver_count=clean.get("cleaned", 0),
        blocked_count=clean.get("blocked", 0),
        dq_failed=clean.get("dq_failed", 0),
        status="gold",
    )
    score = await score_batch_from_scrape(scrape_id=scrape["scrape_id"])
    await update_run(
        run_id,
        gold_count=score.get("scored", 0),
        gemini_calls=score.get("gemini_calls", 0),
        groq_calls=score.get("groq_calls", 0),
        llm_cost_usd=score.get("llm_cost_usd", 0),
        status="done",
        finished_at=_now(),
    )
    return {"status": "success"}


async def _retry_clean_pipeline(payload: dict) -> dict:
    """DLQ retry of a failed clean step that carries the run on to scoring.

    Before, a successful clean retry stopped at Silver: the businesses were
    cleaned but never scored, and the run stayed 'failed' (rest of B3).
    """
    run_id = payload.get("run_id")
    clean = await clean_raw_scrape(
        payload["scrape_id"], run_id=run_id, push_to_dlq_on_error=False
    )
    if clean.get("status") != "success":
        return clean
    await update_run(
        run_id,
        silver_count=clean.get("cleaned", 0),
        blocked_count=clean.get("blocked", 0),
        dq_failed=clean.get("dq_failed", 0),
        status="gold",
        error=None,
        message="Recovered by automatic retry.",
    )
    score = await score_batch_from_scrape(scrape_id=payload["scrape_id"])
    await update_run(
        run_id,
        gold_count=score.get("scored", 0),
        gemini_calls=score.get("gemini_calls", 0),
        groq_calls=score.get("groq_calls", 0),
        llm_cost_usd=score.get("llm_cost_usd", 0),
        status="done",
        finished_at=_now(),
    )
    return {"status": "success"}
