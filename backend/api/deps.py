"""Authentication and rate limiting shared by the routers."""

import hmac

from fastapi import Header, HTTPException
from slowapi import Limiter
from slowapi.util import get_remote_address

from backend.config import settings

# Rate limiting (slowapi). Limits are read from settings at request time via
# callables so they can be tuned per environment (and overridden in tests).
#
# Scope note: this backend is called server-to-server by the Next.js proxy
# (with X-API-Key), so get_remote_address sees a single upstream egress IP.
# These limits are therefore a GLOBAL best-effort burst cap across all users
# (in-memory, per-process) — not a per-end-user throttle. That is intentional
# for a single-tenant showcase: it shields the shared SerpApi/LLM budget from
# bursts without a Redis/distributed store. X-Forwarded-For is deliberately NOT
# trusted (it would be trivially spoofable); the durable budget guards are the
# daily FinOps quotas (which are themselves global daily caps).
limiter = Limiter(key_func=get_remote_address)


def scrape_rate_limit() -> str:
    return settings.scrape_rate_limit


def score_rate_limit() -> str:
    return settings.score_rate_limit


async def verify_api_key(x_api_key: str = Header(None)):
    """Simple API Key verification for backend webhooks."""
    expected_key = settings.backend_api_key
    if not x_api_key or not hmac.compare_digest(
        x_api_key.encode(), expected_key.encode()
    ):
        raise HTTPException(status_code=401, detail="Unauthorized: Invalid API Key")
    return x_api_key
