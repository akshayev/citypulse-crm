"""Scheduled scrapes (Phase 8): what the scheduler does with a claimed schedule."""

import asyncio
from unittest.mock import AsyncMock

import pytest
from fastapi import HTTPException

from backend import scheduler as sch


def _schedule(**kw):
    return {
        "id": "sched-1",
        "city": "Kochi",
        "niche": "salons",
        "target": 20,
        "created_by": "admin-1",
        "due_at": "2026-12-10T03:30:00+00:00",
        "next_run_at": "2026-12-11T03:30:00+00:00",
        "missed": False,
        **kw,
    }


@pytest.fixture
def world(mocker):
    w = type("W", (), {})()
    w.runs = []

    async def create_run(city, niche, target=20, **kw):
        w.runs.append({"city": city, "niche": niche, "target": target, **kw})
        return f"run-{len(w.runs)}"

    mocker.patch.object(sch, "create_run", create_run)
    w.usage = mocker.patch.object(
        sch, "get_serpapi_month_usage", AsyncMock(return_value=10)
    )
    w.quota = mocker.patch.object(
        sch, "check_and_increment_scraper_quota", AsyncMock(return_value=True)
    )
    w.result = mocker.patch.object(sch, "_set_schedule_result", AsyncMock())
    w.notify = mocker.patch.object(sch, "notify_admins", AsyncMock(return_value=1))
    w.status = mocker.patch.object(
        sch,
        "_run_status",
        AsyncMock(return_value={"status": "done", "new_count": 14, "message": "ok"}),
    )
    w.pipeline = AsyncMock()
    mocker.patch.object(sch.settings, "max_serpapi_searches_per_month", 250)
    mocker.patch.object(sch.settings, "schedule_budget_reserve", 0.2)
    return w


def _run(s, w):
    return asyncio.run(sch.run_schedule(s, w.pipeline))


def test_due_schedule_runs_pipeline_as_schedule(world):
    assert _run(_schedule(), world) == "done"
    run = world.runs[0]
    assert run["trigger"] == "schedule"
    assert run["schedule_id"] == "sched-1"
    assert run["created_by"] == "admin-1"
    kw = world.pipeline.await_args.kwargs
    assert kw["run_id"] == "run-1" and kw["created_by"] == "admin-1"
    assert kw["target"] == 20
    world.result.assert_awaited_with("sched-1", "run-1", "done")
    msg = world.notify.await_args.args[0]
    assert msg["title"] == "Scheduled scrape: 14 new salons in Kochi"
    assert msg["url"] == "/dashboard/scrapes"


def test_failed_run_notifies_failure(world):
    world.status.return_value = {"status": "failed", "error": "SerpApi down"}
    assert _run(_schedule(), world) == "failed"
    msg = world.notify.await_args.args[0]
    assert msg["title"] == "Scheduled scrape failed"
    assert "SerpApi down" in msg["body"]


def test_missed_schedule_is_skipped(world):
    assert _run(_schedule(missed=True), world) == "skipped"
    world.pipeline.assert_not_awaited()
    world.quota.assert_not_awaited()
    run = world.runs[0]
    assert run["status"] == "skipped" and run["trigger"] == "schedule"
    assert "asleep at Thu 9:00 AM" in run["message"]
    assert "Next run Fri 9:00 AM" in run["message"]
    assert world.notify.await_args.args[0]["title"] == "Scheduled scrape skipped"


def test_budget_reserve_skips(world):
    world.usage.return_value = 201  # 49 left, reserve is 50
    assert _run(_schedule(), world) == "skipped"
    world.pipeline.assert_not_awaited()
    world.quota.assert_not_awaited()
    assert "only 49 of 250 searches left" in world.runs[0]["message"]
    world.result.assert_awaited_with("sched-1", "run-1", "skipped")


def test_budget_exactly_at_reserve_runs(world):
    world.usage.return_value = 200  # 50 left = reserve
    assert _run(_schedule(), world) == "done"


def test_daily_quota_skips(world):
    world.quota.side_effect = HTTPException(status_code=429, detail="quota")
    assert _run(_schedule(), world) == "skipped"
    world.pipeline.assert_not_awaited()
    assert "scrape runs is used up" in world.runs[0]["message"]


def test_reserve_has_a_floor(mocker):
    mocker.patch.object(sch.settings, "max_serpapi_searches_per_month", 5)
    mocker.patch.object(sch.settings, "schedule_budget_reserve", 0.2)
    assert sch.budget_reserve() == 3


def test_tick_uses_claim_and_survives_a_crash(world, mocker):
    claim = mocker.patch.object(
        sch,
        "_claim",
        AsyncMock(return_value=[_schedule(id="a"), _schedule(id="b")]),
    )
    calls = []

    async def flaky(s, run_pipeline):
        calls.append(s["id"])
        if s["id"] == "a":
            raise RuntimeError("boom")
        return "done"

    mocker.patch.object(sch, "run_schedule", flaky)
    out = asyncio.run(sch.scheduler_tick(world.pipeline))
    claim.assert_awaited_once()
    assert calls == ["a", "b"]
    assert out == ["failed", "done"]


def test_schedule_message_nothing_new():
    from backend.notifications.push import schedule_message

    msg = schedule_message("done", "Kochi", "gyms", new_count=0)
    assert msg["title"] == "Scheduled scrape: nothing new for gyms in Kochi"


# --- data retention (Phase 9) ------------------------------------------------
from datetime import datetime  # noqa: E402

_IST = sch.IST


def _ist(s):
    return datetime.fromisoformat(s).replace(tzinfo=_IST)


def test_retention_waits_until_3am_ist():
    assert not sch.retention_due(None, _ist("2026-12-11T02:59"))
    assert sch.retention_due(None, _ist("2026-12-11T03:00"))


def test_retention_once_per_ist_day():
    last = _ist("2026-12-11T03:01")
    assert not sch.retention_due(last, _ist("2026-12-11T23:59"))
    assert sch.retention_due(last, _ist("2026-12-12T03:00"))
    # 22:00 UTC on the 11th is 03:30 IST on the 12th: a new India day.
    assert sch.retention_due(last, datetime.fromisoformat("2026-12-11T22:00+00:00"))


def test_retention_tick_calls_rpc_only_when_due(mocker):
    db = mocker.MagicMock()
    db.rpc.return_value.execute.return_value = mocker.MagicMock(data={"raw_scrapes": 2})
    mocker.patch.object(sch, "get_supabase_client", return_value=db)
    mocker.patch.object(
        sch, "_retention_last_run", AsyncMock(return_value=_ist("2026-12-11T03:05"))
    )
    assert asyncio.run(sch.retention_tick(_ist("2026-12-11T10:00"))) is None
    db.rpc.assert_not_called()
    assert asyncio.run(sch.retention_tick(_ist("2026-12-12T03:10"))) == {
        "raw_scrapes": 2
    }
    db.rpc.assert_called_once_with("run_retention", {})
