"""Phase 1 — smart scraping: new-only fetch loop, cursors, budget, areas, dups."""

import asyncio

import pytest

import backend.scraper.serpapi_client as sc
from backend.scraper.areas import parse_areas
from backend.scraper.normalize import extract_domain, normalize_phone


def _items(prefix: str, n: int) -> list[dict]:
    return [
        {
            "place_id": f"{prefix}{i}",
            "data_cid": f"cid-{prefix}{i}",
            "title": f"Shop {prefix}{i}",
            "phone": f"+91 98765 4{i:04d}",
            "gps_coordinates": {"latitude": 12.9, "longitude": 77.6},
            "thumbnail": f"https://img/{prefix}{i}.jpg",
        }
        for i in range(n)
    ]


class FakeWorld:
    """In-memory stand-in for SerpApi + the scrape_state DB helpers."""

    def __init__(self, pages=None, verdicts=None, budget=100, areas=None):
        self.pages = pages or {}  # (query, start) -> items
        self.verdicts = verdicts or {}  # place_id -> verdict row
        self.budget = budget
        self.areas = areas or []
        self.cursors: dict[tuple, dict] = {}
        self.fetches: list[tuple] = []
        self.possible: list[dict] = []
        self.tagged: list = []
        self.stored: list[dict] = []
        self.area_calls = 0

    def install(self, mocker):
        w = self

        async def load_cursor(city_norm, niche, area=""):
            key = (city_norm, niche, area)
            cur = w.cursors.get(key)
            if cur:
                return dict(cur, backlog=list(cur.get("backlog", [])))
            return {
                "city_norm": city_norm,
                "niche": niche,
                "area": area,
                "next_start": 0,
                "exhausted": False,
                "pages_fetched": 0,
                "backlog": [],
            }

        async def save_cursor(cur):
            w.cursors[(cur["city_norm"], cur["niche"], cur["area"])] = dict(cur)

        async def reserve():
            if w.budget <= 0:
                return False
            w.budget -= 1
            return True

        async def classify(cands):
            return {
                c["place_id"]: w.verdicts.get(c["place_id"], {"verdict": "new"})
                for c in cands
            }

        async def record(rows):
            w.possible.extend(rows)

        async def tag(ids, tags):
            w.tagged.append((ids, tags))

        async def areas(city):
            w.area_calls += 1
            return list(w.areas)

        async def fetch(query, start):
            w.fetches.append((query, start))
            return list(w.pages.get((query, start), []))

        async def store(raw, city, niche, created_by, source):
            w.stored.append(raw)
            return {
                "status": "success",
                "scrape_id": "scrape-1",
                "count": len(raw["local_results"]),
            }

        mocker.patch.object(sc, "load_cursor", load_cursor)
        mocker.patch.object(sc, "save_cursor", save_cursor)
        mocker.patch.object(sc, "reserve_serpapi_search", reserve)
        mocker.patch.object(sc, "classify_candidates", classify)
        mocker.patch.object(sc, "record_possible_duplicates", record)
        mocker.patch.object(sc, "tag_existing_leads", tag)
        mocker.patch.object(sc, "get_city_areas", areas)
        mocker.patch.object(sc, "_fetch_page", fetch)
        mocker.patch.object(sc, "_store_and_return", store)
        mocker.patch.object(sc.settings, "serpapi_key", "test-key")
        return self


Q = "salons in Kochi"


def _run(target=20, **kw):
    return asyncio.run(sc.scrape_google_maps("Kochi", "salons", target=target, **kw))


def test_max_pages_for():
    assert sc.max_pages_for(10) == 2
    assert sc.max_pages_for(20) == 2
    assert sc.max_pages_for(40) == 4
    assert sc.max_pages_for(60) == 6
    assert sc.max_pages_for(500) == 8


def test_stops_at_target_and_keeps_overflow_as_backlog(mocker):
    w = FakeWorld(pages={(Q, 0): _items("a", 20)}).install(mocker)
    res = _run(target=10)
    assert res["status"] == "success"
    assert res["new_count"] == 10
    assert len(w.stored[0]["local_results"]) == 10
    assert w.fetches == [(Q, 0)]
    base = w.cursors[("kochi", "salons", "")]
    assert base["next_start"] == 20
    assert len(base["backlog"]) == 10  # the other 10 wait for the next run


def test_next_run_uses_backlog_first_without_searching(mocker):
    w = FakeWorld(pages={(Q, 0): _items("a", 20)}).install(mocker)
    _run(target=10)
    w.fetches.clear()
    res = _run(target=10)
    assert res["new_count"] == 10
    assert res["searches_used"] == 0
    assert w.fetches == []
    names = {i["place_id"] for i in w.stored[1]["local_results"]}
    assert names == {f"a{i}" for i in range(10, 20)}


def test_continues_from_cursor_and_skips_known(mocker):
    known = {
        f"a{i}": {"verdict": "existing", "match_place_id": f"a{i}"} for i in range(20)
    }
    w = FakeWorld(
        pages={(Q, 0): _items("a", 20), (Q, 20): _items("b", 20)},
        verdicts=known,
    ).install(mocker)
    res = _run(target=20)
    assert res["new_count"] == 20
    assert res["existing_count"] == 20
    assert res["searches_used"] == 2
    assert w.fetches == [(Q, 0), (Q, 20)]
    # Existing leads picked up this run's tags instead of being overwritten.
    ids, tags = w.tagged[0]
    assert len(ids) == 20 and tags == ["salons", "kochi"]


def test_respects_page_budget(mocker):
    allknown = {f"{p}{i}": {"verdict": "existing"} for p in "abcd" for i in range(20)}
    pages = {(Q, s): _items(p, 20) for p, s in zip("abcd", (0, 20, 40, 60))}
    w = FakeWorld(pages=pages, verdicts=allknown).install(mocker)
    res = _run(target=20)  # max 2 pages
    assert len(w.fetches) == 2
    assert res["status"] == "no_new"
    assert res["exhausted"] is False


def test_monthly_budget_stops_cleanly(mocker):
    w = FakeWorld(pages={(Q, 0): _items("a", 20)}, budget=0).install(mocker)
    res = _run(target=20)
    assert res["status"] == "no_new"
    assert res["budget_exhausted"] is True
    assert w.fetches == []


def test_short_page_exhausts_cursor_and_widens_to_areas(mocker):
    aq = "salons in Edappally, Kochi"
    w = FakeWorld(
        pages={(Q, 0): _items("a", 5), (aq, 0): _items("e", 20)},
        areas=["Edappally"],
    ).install(mocker)
    res = _run(target=20)
    assert w.cursors[("kochi", "salons", "")]["exhausted"] is True
    assert w.fetches == [(Q, 0), (aq, 0)]
    assert res["new_count"] == 20
    assert res["areas_used"] == ["Edappally"]
    assert res["exhausted"] is False


def test_areas_not_requested_while_city_query_has_results(mocker):
    w = FakeWorld(pages={(Q, 0): _items("a", 20)}, areas=["X"]).install(mocker)
    _run(target=20)
    assert w.area_calls == 0


def test_everything_exhausted_reports_no_new(mocker):
    w = FakeWorld(
        pages={(Q, 0): _items("a", 3)},
        verdicts={f"a{i}": {"verdict": "existing"} for i in range(3)},
        areas=[],
    ).install(mocker)
    res = _run(target=20)
    assert res["status"] == "no_new"
    assert res["exhausted"] is True


def test_duplicates_within_run_are_dropped(mocker):
    page = _items("a", 20)
    dup = dict(page[0], place_id="other-id")  # same cid, different place id
    w = FakeWorld(pages={(Q, 0): page + [page[1], dup]}).install(mocker)
    res = _run(target=60)
    assert res["new_count"] == 20


def test_verdict_counts_and_possible_duplicates(mocker):
    verdicts = {
        "a0": {"verdict": "dnc"},
        "a1": {"verdict": "rejected", "match_place_id": "a1"},
        "a2": {"verdict": "duplicate", "match_place_id": "z"},
        "a3": {
            "verdict": "possible_duplicate",
            "match_place_id": "z9",
            "similarity": 0.91,
            "distance_m": 20.0,
        },
    }
    w = FakeWorld(pages={(Q, 0): _items("a", 20)}, verdicts=verdicts).install(mocker)
    res = _run(target=60, run_id="run-1")
    assert res["dnc_count"] == 1
    assert res["rejected_count"] == 1
    assert res["duplicate_count"] == 1
    assert res["possible_duplicate_count"] == 1
    assert res["new_count"] == 16
    assert w.possible[0]["place_id"] == "a3"
    assert w.possible[0]["match_place_id"] == "z9"
    assert w.possible[0]["run_id"] == "run-1"
    stored_ids = {i["place_id"] for i in w.stored[0]["local_results"]}
    assert not stored_ids & {"a0", "a1", "a2", "a3"}


def test_empty_serpapi_result_does_not_use_selenium(mocker):
    w = FakeWorld(pages={}, areas=[]).install(mocker)
    sel = mocker.patch.object(sc, "scrape_google_maps_selenium")
    res = _run(target=20)
    sel.assert_not_called()
    assert res["status"] == "no_new"
    assert res["exhausted"] is True


def test_serpapi_failure_on_first_page_falls_back_to_selenium(mocker):
    w = FakeWorld().install(mocker)
    mocker.patch.object(sc.settings, "enable_selenium_fallback", True)

    async def boom(query, start):
        raise RuntimeError("SerpApi error: Invalid API key")

    mocker.patch.object(sc, "_fetch_page", boom)

    async def selenium(city, niche):
        return {"count": 2, "raw_data": {"local_results": _items("s", 2)}}

    mocker.patch.object(sc, "scrape_google_maps_selenium", selenium)
    res = _run(target=20)
    assert res["status"] == "success"
    assert res["source"] == "selenium_fallback"
    assert res["new_count"] == 2


def test_fetch_page_treats_empty_marker_as_no_results(mocker):
    mocker.patch.object(
        sc,
        "_serpapi_search",
        return_value={"error": "Google hasn't returned any results for this query."},
    )
    assert asyncio.run(sc._fetch_page(Q, 0)) == []


def test_fetch_page_raises_on_real_error(mocker):
    mocker.patch.object(sc, "_serpapi_search", return_value={"error": "Invalid key"})
    with pytest.raises(RuntimeError):
        asyncio.run(sc._fetch_page(Q, 0))


def test_parse_areas_cleans_list():
    text = '{"areas": ["Edappally", " Kakkanad ", "edappally", "Kochi", 5, ""]}'
    assert parse_areas(text, "Kochi") == ["Edappally", "Kakkanad"]


def test_normalizers():
    assert normalize_phone("+91 98765 43210") == "9876543210"
    assert normalize_phone("098765 43210") == "9876543210"
    assert extract_domain("HTTPS://www.Glow.in/book?x=1") == "glow.in"


# ---------------------------------------------------------------------------
# Pipeline + cleaner + duplicate review
# ---------------------------------------------------------------------------
from types import SimpleNamespace  # noqa: E402
from unittest.mock import AsyncMock, MagicMock  # noqa: E402

from fastapi.testclient import TestClient  # noqa: E402

import backend.main as main  # noqa: E402
from backend.ai_pipeline import cleaner  # noqa: E402


def test_no_new_run_ends_done_with_message(mocker):
    updates = []

    async def update_run(run_id, **fields):
        updates.append(fields)

    mocker.patch.object(main, "update_run", update_run)
    mocker.patch.object(
        main,
        "scrape_google_maps",
        AsyncMock(
            return_value={
                "status": "no_new",
                "count": 0,
                "target": 20,
                "new_count": 0,
                "existing_count": 20,
                "exhausted": True,
                "areas_used": [],
                "searches_used": 1,
            }
        ),
    )
    clean = mocker.patch.object(main, "clean_raw_scrape", AsyncMock())
    asyncio.run(main._run_full_pipeline("Kochi", "salons", run_id="r1", target=20))
    clean.assert_not_called()
    last = updates[-1]
    assert last["status"] == "done"
    assert last["existing_count"] == 20
    assert "No new businesses left" in last["message"]


def test_run_message_variants():
    assert "budget" in main._run_message(
        {"budget_exhausted": True, "new_count": 3, "target": 20}, "Kochi", "salons"
    )
    assert "only 4" in main._run_message(
        {"exhausted": True, "new_count": 4, "target": 20}, "Kochi", "salons"
    )
    assert main._run_message({"new_count": 20, "target": 20}, "K", "s") is None


def test_scrape_request_rejects_odd_target():
    client = TestClient(main.app)
    r = client.post(
        "/api/scrape",
        json={"city": "Kochi", "niche": "salons", "target": 33},
        headers={"x-api-key": "dev-secret-key-123"},
    )
    assert r.status_code == 422


def test_cleaner_writes_photo_cid_domain(mocker):
    item = {
        "place_id": "p1",
        "data_cid": 123,
        "title": "Glow",
        "phone": "+91 98765 43210",
        "website": "https://www.glow.in/x",
        "thumbnail": "https://lh5/glow.jpg",
        "serpapi_thumbnail": "https://serpapi/glow.jpg",
        "types": ["Beauty salon", "Spa"],
    }
    raw = MagicMock()
    raw.select.return_value.eq.return_value.execute.return_value = SimpleNamespace(
        data=[{"raw_data": {"local_results": [item]}, "city": "Kochi", "niche": "s"}]
    )
    shops = MagicMock()
    db = MagicMock()
    db.table.side_effect = lambda n: raw if n == "raw_scrapes" else shops
    mocker.patch.object(cleaner, "get_supabase_client", lambda: db)
    mocker.patch.object(cleaner, "_check_dnc", AsyncMock(return_value=False))

    res = asyncio.run(cleaner.clean_raw_scrape("sid", run_id="run-1"))
    assert res["cleaned"] == 1
    row = shops.upsert.call_args[0][0]
    assert row["thumbnail_url"] == "https://lh5/glow.jpg"
    assert row["serpapi_thumbnail"] == "https://serpapi/glow.jpg"
    assert row["data_cid"] == "123"
    assert row["website_domain"] == "glow.in"
    assert row["google_types"] == ["Beauty salon", "Spa"]
    assert row["phone"] == "9876543210"
    assert row["first_seen_run_id"] == "run-1"


def _dup_db(status="pending"):
    cand = {
        "id": "00000000-0000-0000-0000-000000000001",
        "place_id": "p9",
        "item": {"place_id": "p9", "title": "Sharp Cuts"},
        "city": "Kochi",
        "niche": "salons",
        "status": status,
    }
    dups = MagicMock()
    dups.select.return_value.eq.return_value.limit.return_value.execute.return_value = (
        SimpleNamespace(data=[cand])
    )
    raw = MagicMock()
    raw.insert.return_value.execute.return_value = SimpleNamespace(data=[{"id": "s1"}])
    db = MagicMock()
    db.table.side_effect = lambda n: dups if n == "duplicate_candidates" else raw
    return db, dups


URL = "/api/duplicates/00000000-0000-0000-0000-000000000001"
H = {"x-api-key": "dev-secret-key-123"}


def test_duplicate_discard(mocker):
    db, dups = _dup_db()
    mocker.patch.object(main, "get_supabase_client", lambda: db)
    r = TestClient(main.app).post(f"{URL}/discard", headers=H)
    assert r.status_code == 200 and r.json()["status"] == "discarded"
    assert dups.update.call_args[0][0]["status"] == "discarded"


def test_duplicate_keep_runs_clean_and_score(mocker):
    db, dups = _dup_db()
    mocker.patch.object(main, "get_supabase_client", lambda: db)
    clean = mocker.patch.object(
        main,
        "clean_raw_scrape",
        AsyncMock(return_value={"status": "success", "cleaned": 1}),
    )
    score = mocker.patch.object(
        main, "score_batch_from_scrape", AsyncMock(return_value={"scored": 1})
    )
    r = TestClient(main.app).post(f"{URL}/keep", headers=H, json={})
    assert r.status_code == 200 and r.json()["scored"] == 1
    clean.assert_awaited_once()
    score.assert_awaited_once()
    assert dups.update.call_args[0][0]["status"] == "kept"


def test_duplicate_already_reviewed_is_409(mocker):
    db, _ = _dup_db(status="kept")
    mocker.patch.object(main, "get_supabase_client", lambda: db)
    r = TestClient(main.app).post(f"{URL}/keep", headers=H)
    assert r.status_code == 409


def test_duplicate_bad_action_or_auth():
    c = TestClient(main.app)
    assert c.post(f"{URL}/merge", headers=H).status_code == 422
    assert c.post(f"{URL}/keep").status_code == 401


def test_shared_hosts_are_not_business_domains():
    from backend.scraper.normalize import business_domain

    assert business_domain("https://www.instagram.com/glow_salon") is None
    assert business_domain("https://wa.link/abc") is None
    assert business_domain("https://linktr.ee/glow") is None
    assert business_domain("https://glow.in/") == "glow.in"
    payload = sc._candidate_payload(
        {"title": "X", "website": "https://instagram.com/x"}, "p1"
    )
    assert payload["domain"] is None


def test_failed_run_keeps_backlog(mocker):
    w = FakeWorld(pages={(Q, 0): _items("a", 20)}).install(mocker)
    _run(target=10)  # leaves 10 in backlog, cursor at 20
    for i in range(10, 20):  # backlog businesses meanwhile became known
        w.verdicts[f"a{i}"] = {"verdict": "existing"}

    async def boom(query, start):
        raise RuntimeError("SerpApi error: Failed to retrieve maps results.")

    mocker.patch.object(sc, "_fetch_page", boom)

    async def no_chrome(city, niche):
        raise RuntimeError("Selenium fallback unavailable")

    mocker.patch.object(sc, "scrape_google_maps_selenium", no_chrome)
    mocker.patch.object(sc, "push_to_dlq", AsyncMock())
    res = _run(target=10)
    assert res["status"] == "error"
    assert len(w.cursors[("kochi", "salons", "")]["backlog"]) == 10


def test_backlog_results_kept_when_first_fetch_fails(mocker):
    w = FakeWorld(pages={(Q, 0): _items("a", 20)}).install(mocker)
    _run(target=10)

    async def boom(query, start):
        raise RuntimeError("SerpApi error: Failed to retrieve maps results.")

    mocker.patch.object(sc, "_fetch_page", boom)
    res = _run(target=20)  # backlog gives 10, then the fetch fails
    assert res["status"] == "success"
    assert res["new_count"] == 10
    assert w.cursors[("kochi", "salons", "")]["backlog"] == []
    assert w.cursors[("kochi", "salons", "")]["next_start"] == 20  # page retried


def test_fetch_page_retries_transient_error_once(mocker):
    mocker.patch.object(sc, "_TRANSIENT_RETRY_DELAY", 0)
    search = mocker.patch.object(
        sc,
        "_serpapi_search",
        side_effect=[
            {"error": "Failed to retrieve maps results."},
            {"local_results": _items("a", 3)},
        ],
    )
    assert len(asyncio.run(sc._fetch_page(Q, 40))) == 3
    assert search.call_count == 2


def test_dlq_scrape_retry_runs_whole_pipeline(mocker):
    mocker.patch.object(
        main,
        "scrape_google_maps",
        AsyncMock(
            return_value={
                "status": "success",
                "scrape_id": "s9",
                "count": 4,
                "new_count": 4,
            }
        ),
    )
    mocker.patch.object(main, "create_run", AsyncMock(return_value="r9"))
    mocker.patch.object(main, "update_run", AsyncMock())
    clean = mocker.patch.object(
        main,
        "clean_raw_scrape",
        AsyncMock(return_value={"status": "success", "cleaned": 4}),
    )
    score = mocker.patch.object(
        main, "score_batch_from_scrape", AsyncMock(return_value={"scored": 4})
    )
    res = asyncio.run(
        main._retry_scrape_pipeline({"city": "Kochi", "niche": "salons", "target": 10})
    )
    assert res["status"] == "success"
    clean.assert_awaited_once()
    score.assert_awaited_once()
    assert main.update_run.await_args_list[-1].kwargs["status"] == "done"


def test_fallback_off_goes_to_dlq_without_selenium(mocker):
    """B18: with the fallback off (the default), an outage never tries Chrome."""
    FakeWorld().install(mocker)
    mocker.patch.object(sc.settings, "enable_selenium_fallback", False)

    async def boom(query, start):
        raise RuntimeError("SerpApi error: Invalid API key")

    mocker.patch.object(sc, "_fetch_page", boom)
    sel = mocker.patch.object(sc, "scrape_google_maps_selenium")
    dlq = mocker.patch.object(sc, "push_to_dlq", AsyncMock())
    res = _run(target=20)
    sel.assert_not_called()
    assert res["status"] == "error"
    assert "fallback scraper is off" in res["error"]
    dlq.assert_awaited_once()


def test_scraper_module_does_not_import_selenium():
    # Selenium is imported inside the fallback only, so the app loads without it.
    assert not hasattr(sc, "webdriver")


def test_dlq_clean_retry_continues_to_scoring(mocker):
    """B3: a successful clean retry scores the leads and finishes the run."""
    mocker.patch.object(main, "update_run", AsyncMock())
    clean = mocker.patch.object(
        main,
        "clean_raw_scrape",
        AsyncMock(return_value={"status": "success", "cleaned": 5}),
    )
    score = mocker.patch.object(
        main, "score_batch_from_scrape", AsyncMock(return_value={"scored": 5})
    )
    res = asyncio.run(main._retry_clean_pipeline({"scrape_id": "s1", "run_id": "r1"}))
    assert res["status"] == "success"
    assert clean.await_args.kwargs["run_id"] == "r1"
    score.assert_awaited_once_with(scrape_id="s1")
    last = main.update_run.await_args_list[-1]
    assert last.args[0] == "r1" and last.kwargs["status"] == "done"


def test_dlq_clean_retry_failure_stops(mocker):
    mocker.patch.object(main, "update_run", AsyncMock())
    mocker.patch.object(
        main,
        "clean_raw_scrape",
        AsyncMock(return_value={"status": "error", "error": "still broken"}),
    )
    score = mocker.patch.object(main, "score_batch_from_scrape", AsyncMock())
    res = asyncio.run(main._retry_clean_pipeline({"scrape_id": "s1"}))
    assert res["status"] == "error"
    score.assert_not_awaited()


def test_cleaner_maps_raw_source_to_shop_source():
    from backend.ai_pipeline import cleaner

    assert cleaner._SOURCES["serpapi"] == "google_maps"
    assert cleaner._SOURCES["selenium_fallback"] == "google_maps_browser"
    assert cleaner._SOURCES["duplicate_review"] == "duplicate_review"
