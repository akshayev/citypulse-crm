"""
CityPulse CRM — Backend Configuration
Loads environment variables and provides app-wide settings.
"""

import warnings
from pathlib import Path

from pydantic import model_validator
from pydantic_settings import BaseSettings
from typing import List

_BACKEND_DIR = Path(__file__).resolve().parent

# Insecure placeholder values that must never be used in production.
_INSECURE_API_KEYS = {"", "dev-secret-key-123", "changeme"}


class Settings(BaseSettings):
    """Application settings loaded from environment variables."""

    # Deployment environment: "development" (default) or "production".
    app_env: str = "development"

    # Supabase (Postgres + Auth)
    supabase_url: str
    supabase_service_role_key: str

    # Third-party APIs
    serpapi_key: str | None = None
    gemini_api_key: str

    # Free LLM fallback (Groq) — used when Gemini errors or is over its daily cap
    groq_api_key: str | None = None
    groq_model: str = "openai/gpt-oss-120b"

    # Security
    backend_api_key: str = "dev-secret-key-123"

    # Server
    host: str = "0.0.0.0"
    port: int = 8000
    cors_origins: str = "http://localhost:3000"

    # FinOps Limits (spec: 03-Security-and-Compliance.md)
    max_gemini_calls_per_day: int = 50
    max_scraper_runs_per_day: int = 20

    # Smart scraping (Phase 1): SerpApi monthly budget (free plan = 250
    # searches/month), when an exhausted city+niche sweep starts over, and the
    # thresholds for holding a "possible duplicate" for admin review.
    max_serpapi_searches_per_month: int = 250
    scrape_cursor_reset_days: int = 30
    possible_dup_similarity: float = 0.8
    possible_dup_distance_m: float = 75.0

    # API hardening (B2): per-route rate limits (slowapi syntax), request body
    # cap, and the staleness window after which the DLQ worker is considered
    # unhealthy for the readiness probe.
    scrape_rate_limit: str = "10/minute"
    score_rate_limit: str = "20/minute"
    max_request_bytes: int = 65536  # 64 KB — generous for our small JSON bodies
    dlq_heartbeat_max_age_seconds: int = 180  # 3x the 60s worker loop interval

    # Follow-up reminders over web push (Phase 4). Off unless both keys are set.
    # The subject is a contact URL push services can reach us at.
    vapid_public_key: str | None = None
    vapid_private_key: str | None = None
    vapid_subject: str = "https://citypulse-crm.vercel.app"
    reminder_interval_seconds: int = 60

    # Scheduled scrapes (Phase 8). The scheduler checks for due schedules every
    # SCHEDULE_INTERVAL_SECONDS. A scheduled run is skipped when fewer than
    # SCHEDULE_BUDGET_RESERVE (a share of the monthly SerpApi cap) searches are
    # left, so manual scrapes still work late in the month.
    schedule_interval_seconds: int = 60
    schedule_budget_reserve: float = 0.2

    # The headless-Chrome fallback scraper (B18). The Docker image has no Chrome,
    # so it is off unless a host that has Chrome turns it on.
    enable_selenium_fallback: bool = False

    # Public address of the web app; invite links point here (Phase 5).
    site_url: str = "https://citypulse-crm.vercel.app"

    # Error tracking (B3): Sentry stays disabled unless a DSN is provided, so
    # local/dev/CI runs never phone home. traces_sample_rate is kept low to stay
    # within free-tier transaction budgets.
    sentry_dsn: str | None = None
    sentry_traces_sample_rate: float = 0.1

    # Structured JSON logging — on by default in production for log aggregation,
    # off in development for human-readable console logs.
    log_json: bool = False

    @property
    def cors_origin_list(self) -> List[str]:
        return [origin.strip() for origin in self.cors_origins.split(",")]

    @model_validator(mode="after")
    def _guard_production_secrets(self) -> "Settings":
        """Fail closed: refuse to start in production with an insecure API key."""
        if self.app_env == "production" and self.backend_api_key in _INSECURE_API_KEYS:
            raise ValueError(
                "BACKEND_API_KEY must be set to a strong, non-default value when "
                "APP_ENV=production (got an insecure placeholder)."
            )
        if self.app_env != "production" and self.backend_api_key in _INSECURE_API_KEYS:
            warnings.warn(
                "BACKEND_API_KEY is an insecure placeholder. Set a strong value "
                "and APP_ENV=production before deploying.",
                stacklevel=2,
            )
        return self

    class Config:
        env_file = (str(_BACKEND_DIR / ".env"), str(_BACKEND_DIR.parent / ".env"))
        env_file_encoding = "utf-8"


settings = Settings()

# Configuration settings
