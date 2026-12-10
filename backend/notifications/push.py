"""
CityPulse CRM — follow-up reminders over web push (Phase 4).

Every REMINDER_INTERVAL_SECONDS the worker:
  1. claims follow-ups that just came due (claim_due_reminders) and sends one
     notification per rep;
  2. between 09:00 and 13:00 India time, sends each rep one morning summary
     (claim_daily_digests);
  3. tells reps about leads newly given to them, by auto-assignment or an admin
     (claim_new_assignments, Phase 5).
All three RPCs mark what they return in the same statement, so nothing is sent twice.
Without VAPID keys the worker does nothing.
"""

import asyncio
import json
import logging
from collections import defaultdict
from datetime import datetime, timezone

import sentry_sdk
from pywebpush import WebPushException, webpush

from backend.config import settings
from backend.database.supabase_client import get_supabase_client

logger = logging.getLogger(__name__)

# A subscription is dropped after this many failed sends in a row.
MAX_FAILURES = 5

# Plain labels for last_outcome ("call:busy"), mirrored from lib/leads/outcomes.ts.
OUTCOME_LABELS = {
    "call:no_answer": "No answer",
    "call:busy": "Busy, call back",
    "call:wrong_number": "Wrong number",
    "call:not_interested": "Not interested",
    "call:interested": "Interested",
    "call:meeting_booked": "Meeting booked",
    "whatsapp:sent": "WhatsApp sent",
    "whatsapp:replied_interested": "Replied, interested",
    "whatsapp:replied_not_interested": "Replied, not interested",
    "whatsapp:no_reply": "No reply",
    "visit:met_interested": "Met, interested",
    "visit:met_not_interested": "Met, not interested",
    "visit:owner_unavailable": "Owner not available",
    "visit:shop_closed": "Shop closed",
}


def push_enabled() -> bool:
    return bool(settings.vapid_private_key and settings.vapid_public_key)


def due_message(rows: list[dict]) -> dict:
    """One notification for the follow-ups that just came due for one rep."""
    if len(rows) == 1:
        row = rows[0]
        name = row.get("shop_name") or "a lead"
        outcome = OUTCOME_LABELS.get(row.get("last_outcome") or "")
        return {
            "title": f"Follow up: {name}",
            "body": (
                f"Last time: {outcome}" if outcome else "Your follow-up is due now."
            ),
            "url": f"/dashboard/leads/{row['lead_id']}",
            "tag": "followups",
        }
    return {
        "title": f"{len(rows)} follow-ups due now",
        "body": ", ".join((r.get("shop_name") or "a lead") for r in rows[:3])
        + (" and more" if len(rows) > 3 else ""),
        "url": "/dashboard",
        "tag": "followups",
    }


def digest_message(overdue: int, today: int) -> dict:
    total = overdue + today
    body = f"{total} follow-up{'s' if total != 1 else ''}"
    if overdue:
        body += f" ({overdue} overdue)"
    return {
        "title": "Today in CityPulse",
        "body": f"{body}. Tap to start.",
        "url": "/dashboard?start=1",
        "tag": "digest",
    }


def assignment_message(count: int, lead_id: str, shop_name: str | None) -> dict:
    """New leads given to one rep since the last tick."""
    if count == 1:
        return {
            "title": "New lead for you",
            "body": shop_name or "Open it to make the first contact.",
            "url": f"/dashboard/leads/{lead_id}",
            "tag": "assigned",
        }
    return {
        "title": f"{count} new leads for you",
        "body": f"Including {shop_name}." if shop_name else "Open your leads to start.",
        "url": "/dashboard/leads?owner=me",
        "tag": "assigned",
    }


def schedule_message(
    outcome: str,
    city: str,
    niche: str,
    *,
    new_count: int = 0,
    detail: str | None = None,
    schedule_id: str | None = None,
) -> dict:
    """Admin notification for a scheduled scrape (Phase 8).

    outcome: done | failed | skipped.
    """
    where = f"{niche} in {city}"
    if outcome == "done":
        title = (
            f"Scheduled scrape: {new_count} new {where}"
            if new_count
            else f"Scheduled scrape: nothing new for {where}"
        )
        body = detail or "Open Scrapes to see the run."
    elif outcome == "skipped":
        title = "Scheduled scrape skipped"
        body = f"{where}. {detail}" if detail else where
    else:
        title = "Scheduled scrape failed"
        body = f"{where}: {detail}" if detail else where
    return {
        "title": title,
        "body": body[:240],
        "url": "/dashboard/scrapes",
        "tag": f"schedule-{schedule_id}" if schedule_id else "schedule",
    }


async def notify_admins(payload: dict) -> int:
    """Send to every active admin's devices. No push keys = nothing sent."""
    if not push_enabled():
        return 0
    db = get_supabase_client()
    admins = await asyncio.to_thread(
        db.table("profiles").select("id").eq("role", "admin").eq("active", True).execute
    )
    sent = 0
    for row in admins.data or []:
        try:
            sent += await send_to_user(row["id"], payload)
        except Exception as e:  # noqa: BLE001 — a notification must never break a run
            logger.warning(f"push: admin notification failed: {e}")
    return sent


def _send_one(sub: dict, payload: dict) -> None:
    webpush(
        subscription_info={
            "endpoint": sub["endpoint"],
            "keys": {"p256dh": sub["p256dh"], "auth": sub["auth"]},
        },
        data=json.dumps(payload),
        vapid_private_key=settings.vapid_private_key,
        vapid_claims={"sub": settings.vapid_subject},
        ttl=60 * 60 * 12,
        headers={"Urgency": "high"},
        timeout=15,
    )


async def send_to_user(user_id: str, payload: dict) -> int:
    """Send to every device of one user. Returns how many accepted it.

    Expired subscriptions (404/410) are deleted; other failures are counted
    and the subscription is dropped after MAX_FAILURES.
    """
    db = get_supabase_client()
    subs = await asyncio.to_thread(
        db.table("push_subscriptions")
        .select("id, endpoint, p256dh, auth, failures")
        .eq("user_id", user_id)
        .execute
    )
    sent = 0
    for sub in subs.data or []:
        table = db.table("push_subscriptions")
        try:
            await asyncio.to_thread(_send_one, sub, payload)
            sent += 1
            await asyncio.to_thread(
                table.update(
                    {
                        "failures": 0,
                        "last_success_at": datetime.now(timezone.utc).isoformat(),
                    }
                )
                .eq("id", sub["id"])
                .execute
            )
        except WebPushException as e:
            status = getattr(e.response, "status_code", None)
            if status in (404, 410) or sub["failures"] + 1 >= MAX_FAILURES:
                logger.info(f"push: dropping subscription {sub['id']} (HTTP {status})")
                await asyncio.to_thread(table.delete().eq("id", sub["id"]).execute)
            else:
                logger.warning(f"push: send failed (HTTP {status}): {e}")
                await asyncio.to_thread(
                    table.update({"failures": sub["failures"] + 1})
                    .eq("id", sub["id"])
                    .execute
                )
    return sent


async def reminder_tick() -> dict:
    """Send due follow-up reminders and morning summaries. Returns counts."""
    db = get_supabase_client()
    due = await asyncio.to_thread(db.rpc("claim_due_reminders", {}).execute)
    by_user: dict[str, list[dict]] = defaultdict(list)
    for row in due.data or []:
        by_user[row["user_id"]].append(row)
    for user_id, rows in by_user.items():
        await send_to_user(user_id, due_message(rows))

    digests = await asyncio.to_thread(db.rpc("claim_daily_digests", {}).execute)
    for row in digests.data or []:
        await send_to_user(row["user_id"], digest_message(row["overdue"], row["today"]))

    assigned = await asyncio.to_thread(db.rpc("claim_new_assignments", {}).execute)
    for row in assigned.data or []:
        await send_to_user(
            row["user_id"],
            assignment_message(row["lead_count"], row["lead_id"], row.get("shop_name")),
        )

    return {
        "due_users": len(by_user),
        "digests": len(digests.data or []),
        "assigned_users": len(assigned.data or []),
    }


async def reminder_worker() -> None:
    """Background loop started in the app lifespan."""
    if not push_enabled():
        logger.info("Reminders off: VAPID keys are not set.")
        return
    logger.info("Reminder worker running.")
    while True:
        try:
            await reminder_tick()
        except Exception as e:  # never let the loop die
            logger.error(f"reminder tick failed: {e}")
            sentry_sdk.capture_exception(e)
        await asyncio.sleep(settings.reminder_interval_seconds)
