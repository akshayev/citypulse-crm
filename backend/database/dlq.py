"""
CityPulse CRM — Dead Letter Queue (DLQ)
Source: 01-System-Architecture.md

Failed scrapes or Gemini timeouts are pushed to dlq_tasks.
Implements exponential backoff retry logic.
The pipeline must never crash on a single failed lead.

All Supabase calls are blocking; they are run via asyncio.to_thread so the DLQ
worker (and the rest of the event loop) is never blocked.
"""

import asyncio
from datetime import datetime, timedelta, timezone
from uuid import uuid4
from backend.database.supabase_client import get_supabase_client


async def push_to_dlq(
    task_type: str, payload: dict, error_message: str, max_retries: int = 5
) -> str:
    """
    Push a failed task to the Dead Letter Queue.
    Returns the task_id.
    """
    db = get_supabase_client()
    task_id = str(uuid4())

    # First retry in 30 seconds (exponential backoff starts here)
    next_retry = datetime.now(timezone.utc) + timedelta(seconds=30)

    await asyncio.to_thread(
        db.table("dlq_tasks")
        .insert(
            {
                "task_id": task_id,
                "task_type": task_type,
                "payload": payload,
                "error_message": error_message,
                "retry_count": 0,
                "max_retries": max_retries,
                "next_retry_at": next_retry.isoformat(),
                "status": "pending",
            }
        )
        .execute
    )

    return task_id


async def claim_due_tasks(limit: int = 10) -> list:
    """Take the DLQ tasks that are due, each for this worker only.

    claim_dlq_tasks marks them 'retrying' with a 15-minute lease in the same
    statement, so two workers never run one task, and a task a crashed worker
    was holding is picked up again once its lease runs out.
    """
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.rpc("claim_dlq_tasks", {"p_limit": limit}).execute
    )
    return result.data or []


async def get_pending_retries() -> list:
    """Get all DLQ tasks that are due for retry (read-only; status page use)."""
    db = get_supabase_client()
    now = datetime.now(timezone.utc).isoformat()

    result = await asyncio.to_thread(
        db.table("dlq_tasks")
        .select("*")
        .eq("status", "pending")
        .lte("next_retry_at", now)
        .execute
    )

    return result.data or []


async def mark_retrying(task_id: str) -> None:
    """Mark a DLQ task as currently being retried."""
    db = get_supabase_client()
    await asyncio.to_thread(
        db.table("dlq_tasks")
        .update({"status": "retrying"})
        .eq("task_id", task_id)
        .execute
    )


async def mark_resolved(task_id: str) -> None:
    """Mark a DLQ task as successfully resolved after retry."""
    db = get_supabase_client()
    await asyncio.to_thread(
        db.table("dlq_tasks")
        .update({"status": "resolved"})
        .eq("task_id", task_id)
        .execute
    )


async def mark_failed_terminal(task_id: str, error_message: str) -> None:
    """Mark a task as permanently failed (no further retries)."""
    db = get_supabase_client()
    await asyncio.to_thread(
        db.table("dlq_tasks")
        .update({"status": "failed", "error_message": error_message})
        .eq("task_id", task_id)
        .execute
    )


async def mark_failed_retry(task_id: str, error_message: str) -> str | None:
    """
    Book a failed retry: count it and schedule the next try with exponential
    backoff (60s, 120s, 240s, ...), or mark it permanently failed at
    max_retries. One statement (dlq_fail_retry), so concurrent updates can't
    lose a count. Returns the new status.
    """
    db = get_supabase_client()
    result = await asyncio.to_thread(
        db.rpc(
            "dlq_fail_retry", {"p_task": task_id, "p_error": error_message[:2000]}
        ).execute
    )
    data = result.data
    if isinstance(data, list):
        data = data[0] if data else None
        if isinstance(data, dict):
            data = next(iter(data.values()), None)
    return data
