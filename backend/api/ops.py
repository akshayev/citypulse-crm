"""Usage, metrics, dead-letter status and the push test."""

from fastapi import APIRouter, Depends, HTTPException, Request

from backend.api.deps import limiter, score_rate_limit, verify_api_key
from backend.api.schemas import PushTestRequest
from backend.database.finops import get_daily_usage
from backend.database.metrics import get_dlq_status, get_pipeline_metrics
from backend.notifications.push import push_enabled, send_to_user

router = APIRouter()


@router.get("/api/usage", dependencies=[Depends(verify_api_key)])
async def get_usage():
    """Get daily API usage stats for the admin dashboard."""
    usage = await get_daily_usage()
    return usage


@router.get("/api/metrics", dependencies=[Depends(verify_api_key)])
async def get_metrics(days: int = 30):
    """Pipeline observability: funnel, cost, provider split over a window."""
    return await get_pipeline_metrics(days=days)


@router.get("/api/dlq/status", dependencies=[Depends(verify_api_key)])
async def dlq_status():
    """Dead-letter queue health: counts by status + oldest pending."""
    return await get_dlq_status()


@router.post("/api/push/test", dependencies=[Depends(verify_api_key)])
@limiter.limit(score_rate_limit)
async def push_test(request: Request, body: PushTestRequest):
    """Send a test reminder to every device of one user.
    (The Next.js route passes the signed-in user's own id.)"""
    if not push_enabled():
        raise HTTPException(
            status_code=503, detail="Reminders are not set up on the server."
        )
    sent = await send_to_user(
        str(body.user_id),
        {
            "title": "Reminders are on",
            "body": "You'll get a notification here when a follow-up is due.",
            "url": "/dashboard",
            "tag": "test",
        },
    )
    if not sent:
        raise HTTPException(
            status_code=404, detail="No device with reminders turned on."
        )
    return {"sent": sent}
