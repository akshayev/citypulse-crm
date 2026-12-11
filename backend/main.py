"""
CityPulse CRM API.

Creates the FastAPI app: middleware, routers and the background workers.
"""

import asyncio
import logging
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from slowapi import _rate_limit_exceeded_handler
from slowapi.errors import RateLimitExceeded
from starlette.middleware.base import BaseHTTPMiddleware

from backend import scheduler
from backend.api import health, ops, pipeline, users
from backend.api.deps import limiter
from backend.config import settings
from backend.notifications.push import reminder_worker
from backend.observability import configure_logging, init_sentry
from backend.pipeline import retry_worker
from backend.pipeline.runner import mark_interrupted_runs, run_full_pipeline

logging.basicConfig(
    level=logging.INFO, format="%(asctime)s [%(levelname)s] %(name)s: %(message)s"
)
logger = logging.getLogger(__name__)


@asynccontextmanager
async def lifespan(app: FastAPI):
    """App lifespan — starts the DLQ retry worker."""
    # Observability: enable Sentry + JSON logging if configured (both no-op
    # otherwise).
    configure_logging()
    init_sentry()
    # Seed the heartbeat so readiness is healthy immediately at startup, before
    # the worker's first loop iteration runs.
    retry_worker.last_beat = time.monotonic()
    task = asyncio.create_task(retry_worker.dlq_retry_worker())
    reminders = asyncio.create_task(reminder_worker())
    scheduler.last_beat = time.monotonic()
    schedules = asyncio.create_task(scheduler.scheduler_worker(run_full_pipeline))
    logger.info("🚀 CityPulse Backend started. DLQ worker and scheduler running.")
    yield
    task.cancel()
    reminders.cancel()
    schedules.cancel()
    await mark_interrupted_runs()
    logger.info("Backend shutting down.")


app = FastAPI(
    title="CityPulse CRM API",
    description="Event-driven CRM backend with AI-powered lead scoring",
    version="1.0.0",
    lifespan=lifespan,
    # Don't publish the API schema on the public internet in production.
    docs_url=None if settings.app_env == "production" else "/docs",
    redoc_url=None if settings.app_env == "production" else "/redoc",
    openapi_url=None if settings.app_env == "production" else "/openapi.json",
)

# Rate limiting: register the limiter and the 429 handler so the per-route
# @limiter.limit(...) decorators take effect (slowapi reads app.state.limiter).
app.state.limiter = limiter
app.add_exception_handler(RateLimitExceeded, _rate_limit_exceeded_handler)


async def limit_body_size(request: Request, call_next):
    """Best-effort guard that sheds oversized request bodies with 413.

    Inspects Content-Length only, so it does NOT cover chunked/streaming bodies
    that omit the header — acceptable here because our only caller is the JSON
    proxy, which always sends a Content-Length (and Pydantic max_length bounds
    the parsed size regardless). It still runs before routing/auth so honestly
    oversized payloads are rejected before allocating memory or burning quota.
    """
    content_length = request.headers.get("content-length")
    if content_length is not None:
        try:
            if int(content_length) > settings.max_request_bytes:
                return JSONResponse(
                    status_code=413,
                    content={"detail": "Request body too large"},
                )
        except ValueError:
            pass  # malformed header — let downstream parsing reject it
    return await call_next(request)


# Registered BEFORE CORS so CORS ends up the OUTERMOST middleware (Starlette
# runs the last-added middleware first). This way even a short-circuited 413
# response still flows back through CORS and carries the right headers.
app.add_middleware(BaseHTTPMiddleware, dispatch=limit_body_size)

# CORS — allow Next.js frontend (CORS is not a security boundary; backend
# auth relies on the X-API-Key header checked in verify_api_key).
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origin_list,
    allow_credentials=True,
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Content-Type", "X-API-Key"],
)


app.include_router(health.router)
app.include_router(ops.router)
app.include_router(pipeline.router)
app.include_router(users.router)


# ============================================================================
# ENTRY POINT
# ============================================================================

if __name__ == "__main__":
    import uvicorn

    uvicorn.run(
        "backend.main:app",
        host=settings.host,
        port=settings.port,
        reload=True,
    )
