import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock

import pytest
from fastapi import HTTPException

# Required env vars are set in conftest.py before this import.
from backend.database import finops


def test_gemini_quota_allows_when_rpc_returns_true(monkeypatch):
    db = MagicMock()
    db.rpc.return_value.execute.return_value = SimpleNamespace(data=[True])
    monkeypatch.setattr(finops, "get_supabase_client", lambda: db)

    allowed = asyncio.run(finops.check_and_increment_gemini_quota())
    assert allowed is True


def test_gemini_quota_blocks_when_rpc_returns_false(monkeypatch):
    db = MagicMock()
    db.rpc.return_value.execute.return_value = SimpleNamespace(data=[False])
    monkeypatch.setattr(finops, "get_supabase_client", lambda: db)

    with pytest.raises(HTTPException) as exc:
        asyncio.run(finops.check_and_increment_gemini_quota())

    assert exc.value.status_code == 429


def test_gemini_quota_falls_back_when_rpc_fails(monkeypatch):
    db = MagicMock()
    db.rpc.return_value.execute.side_effect = RuntimeError("rpc unavailable")
    monkeypatch.setattr(finops, "get_supabase_client", lambda: db)
    fallback = AsyncMock(return_value=True)
    monkeypatch.setattr(finops, "_fallback_check_gemini", fallback)

    allowed = asyncio.run(finops.check_and_increment_gemini_quota())

    assert allowed is True
    fallback.assert_awaited_once()


def test_scraper_quota_blocks_when_rpc_returns_false(monkeypatch):
    db = MagicMock()
    db.rpc.return_value.execute.return_value = SimpleNamespace(data=[False])
    monkeypatch.setattr(finops, "get_supabase_client", lambda: db)

    with pytest.raises(HTTPException) as exc:
        asyncio.run(finops.check_and_increment_scraper_quota())

    assert exc.value.status_code == 429


def test_today_is_utc_not_server_local(monkeypatch):
    """B12: the usage meter must use the same (UTC) day the DB RPCs write to."""
    import datetime as dt

    class FakeDT(dt.datetime):
        @classmethod
        def now(cls, tz=None):
            # 2026-12-09 22:00 UTC is already 2026-12-10 03:30 in IST
            return cls(2026, 12, 9, 22, 0, tzinfo=tz or dt.timezone.utc)

    monkeypatch.setattr(finops, "datetime", FakeDT)
    assert finops._today_utc() == "2026-12-09"


def test_refund_calls_service_role_rpc(monkeypatch):
    db = MagicMock()
    monkeypatch.setattr(finops, "get_supabase_client", lambda: db)
    asyncio.run(finops.refund_gemini_quota())
    db.rpc.assert_called_once_with("refund_gemini_call")


def test_refund_never_raises(monkeypatch):
    db = MagicMock()
    db.rpc.return_value.execute.side_effect = RuntimeError("boom")
    monkeypatch.setattr(finops, "get_supabase_client", lambda: db)
    asyncio.run(finops.refund_gemini_quota())  # must not raise


def test_failed_gemini_refunds_quota_and_uses_groq(monkeypatch):
    """B13: when Gemini fails after reserving a unit, the unit is given back."""
    from backend.ai_pipeline import scorer

    monkeypatch.setattr(
        scorer, "check_and_increment_gemini_quota", AsyncMock(return_value=True)
    )
    refund = AsyncMock()
    monkeypatch.setattr(scorer, "refund_gemini_quota", refund)

    def boom(_ctx):
        raise RuntimeError("gemini down")

    monkeypatch.setattr(scorer, "_gemini_score_sync", boom)
    monkeypatch.setattr(
        scorer,
        "_groq_score_sync",
        lambda _c: ({"heat_score": 80}, {"provider": "groq"}),
    )
    monkeypatch.setattr(scorer.settings, "groq_api_key", "x", raising=False)

    score, usage = asyncio.run(scorer._llm_heat_score("ctx"))
    assert usage["provider"] == "groq"
    refund.assert_awaited_once()
