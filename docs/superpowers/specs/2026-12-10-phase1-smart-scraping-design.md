# Phase 1: Smart scraping (new-only), duplicates, photos

## Context
Phase 0 is done and deployed. Phase 1 is in the roadmap (`docs/superpowers/specs/2026-12-09-production-roadmap.md`).

**Today:**
- `backend/scraper/serpapi_client.py:57-69` fetches only page 1 (20 results) of `"{niche} in {city}"`. Re-running the same city and niche returns the same 20, and the run shows "0 new" (B15).
- `cleaner.py` re-upserts businesses already known, overwriting their city, niche and `raw_scrape_id`.
- Rejecting a lead only blocks its phone and domain. A business with neither comes back.
- Duplicates are detected by `place_id` only.
- SerpApi's 250 searches a month are not tracked anywhere.
- Leads have no photo.

**Your decisions:**
1. The admin picks how many NEW leads a run should bring (10/20/40/60).
2. Photos use Google's thumbnail URL (no storage copy), with an initials fallback.
3. When a city and niche run out, the search moves automatically to areas of the city (area list suggested once by AI, then saved).
4. Sure duplicates are skipped. Possible duplicates go to an admin "Review duplicates" list.

**Model for this build:**
- Backend, DB and tests (steps 1–6): **Opus 5.5 · high**.
- UI (steps 7–8): **Sonnet 5.5 · medium**.

## 1. Database: one migration `supabase/migrations/20261210000000_smart_scraping.sql`
Also mirror it in `project-docs/schema.sql` and apply it to the cloud DB with `supabase db query --remote`.
- `create extension if not exists pg_trgm`.
- **`cleaned_shops`** gets new columns:
  - `thumbnail_url text`, `serpapi_thumbnail text`, `data_cid text`
  - `website_domain text`, indexed (filled by the cleaner)
  - `google_types text[]`, `first_seen_run_id uuid`
  - A trigram GIN index on `lower(shop_name)` and an index on `phone`.

  Backfill the existing rows in SQL from `raw_scrapes.raw_data->'local_results'`, matched on `place_id`. That fills thumbnails, cid and types, and `website_domain` via `regexp_replace`.
- **`dnc_registry`** gets `place_id varchar unique` and `shop_name text`. A rejected business with no phone or website is then still blocked forever.
- **`scrape_cursors`**: `(id, city_norm, niche, area text default '', next_start int default 0, exhausted bool, pages_fetched int, last_run_at, unique(city_norm, niche, area))`. Cursors are reset after `SCRAPE_CURSOR_RESET_DAYS` (default 30), so newly opened businesses get found.
- **`city_areas`**: `(city_norm, area, position, source 'ai'|'manual', unique(city_norm, area))`.
- **`duplicate_candidates`**:
  - Columns: `id, place_id, match_place_id, item jsonb, city, niche, run_id, similarity real, distance_m real, status 'pending'|'kept'|'discarded', reviewed_by, reviewed_at, created_at`
  - `unique(place_id)`
  - RLS: admin select and update only.
- **`pipeline_runs`** gets new columns:
  - `target_count`, `new_count`, `existing_count`, `rejected_count`, `dnc_count`
  - `duplicate_count`, `possible_duplicate_count`, `searches_used`
  - `areas_used text[]`, `exhausted bool`
- **`daily_api_usage`** gets `serpapi_searches int default 0`.
- **RPC `reserve_serpapi_search(max_month int) returns boolean`**: checks the month-to-date sum below the cap and increments today, atomically (advisory lock). It is restricted to `service_role`, like `increment_scraper_runs`.
- **RPC `classify_scrape_candidates(p jsonb) returns table(place_id, verdict, match_place_id, similarity, distance_m)`**, for `service_role` only. Input rows: `{place_id, data_cid, name, phone_norm, domain, lat, lng}`. The first matching check wins:
  1. `dnc`: phone, domain or place_id in `dnc_registry`.
  2. `rejected`: the place_id or cid belongs to a `crm_leads` row with status `lost`.
  3. `existing`: the place_id or cid is in `cleaned_shops`, or is a candidate already marked `discarded` or `pending`.
  4. `duplicate`: same normalised phone or domain as a different shop.
  5. `possible_duplicate`: `similarity(lower(name)) ≥ 0.8` and within 75 m (haversine on `lat_lng`).
  6. Otherwise `new`.

## 2. Backend scraper: `backend/scraper/serpapi_client.py`
Keep the name `scrape_google_maps(city, niche, created_by=None, *, target=20, run_id=None, push_to_dlq_on_error=True)`, so the DLQ worker in `main.py:122-125` keeps working. The new loop:
- **Queries:** start with the base query `"{niche} in {city}"`. Areas (`"{niche} in {area}, {city}"`) are added lazily, only once the base cursor is exhausted.
- **Page budget:** `max_pages = min(ceil(target/20)*2, 8)`. Before every SerpApi call, `reserve_serpapi_search(settings.max_serpapi_searches_per_month)` must succeed. If the budget is gone mid-run, keep what was found and report it.
- **Each page:**
  - Fetch with `start = cursor.next_start` (0, 20, … up to 100).
  - Drop repeats within the run (seen place_id or cid).
  - Normalise in Python with the cleaner's `_normalize_phone` / `_extract_domain` (moved to a small shared `backend/scraper/normalize.py`).
  - Call `classify_scrape_candidates` once per page and keep the `new` ones, up to `target`.
  - Advance the cursor. Mark it exhausted when a page has fewer than 20 results or `start ≥ 100`.
- **Stop** when `target` new leads are found, the page budget or monthly budget runs out, or every cursor is exhausted.
- **Areas:** `get_city_areas(city)` in a new `backend/scraper/areas.py` reads `city_areas`. If there are none, it asks the LLM once for 10–15 well-known localities/neighbourhoods. It uses Groq first, which is free, with Gemini as fallback; it parses a JSON list, then saves it. If the LLM fails, there is no widening and the run is marked `exhausted`.
- **Possible duplicates** are inserted into `duplicate_candidates`, ignoring ones already there.
- **Existing (not lost) leads seen again:** call the existing `merge_lead_tags(place_ids, [city, niche])`. The run adds tags and never overwrites (B15).
- **Bronze:** one `raw_scrapes` row, `raw_data = {"local_results": new_items, "pages": [{query, area, start, count}], "verdicts": {place_id: verdict}, "source"}`. The cleaner stays backward compatible.
- **Return** the counts plus `exhausted` and `searches_used`. Zero new leads with all cursors exhausted is a `no_new` result, not an error.
- **Selenium fallback:** only when SerpApi raises an exception on the very first page. A real empty result no longer triggers it (part of B18). Its results also go through classify.

## 3. Cleaner: `backend/ai_pipeline/cleaner.py`
- Add `thumbnail_url` (`item.thumbnail`), `serpapi_thumbnail`, `data_cid`, `website_domain`, `google_types` (`types` or `[type]`) and `first_seen_run_id` to `shop_data` and to the `CleanedShop` contract (`contracts.py`).
- `_check_dnc` also checks `place_id`. Keep it as defence in depth, since classify already filtered.

## 4. Pipeline and API: `backend/main.py`, `config.py`, `finops.py`
- `ScrapeRequest.target: Literal[10, 20, 40, 60] = 20`. `create_run` stores `target_count`.
- `_run_full_pipeline` passes `target` and `run_id`, and writes the new count columns at the Bronze stage.
  - If the result is `no_new`, the run ends `done` with the message "No new businesses left for '{niche}' in '{city}' (all areas checked)". Not `failed`.
- Settings:
  - `max_serpapi_searches_per_month=250`
  - `scrape_cursor_reset_days=30`
  - `possible_dup_similarity=0.8`
  - `possible_dup_distance_m=75`
- `get_daily_usage()` adds `serpapi_month_used` and `serpapi_month_limit`.
- New admin endpoints (X-API-Key), each proxied by a Next route that checks the admin role, like `app/api/scrape/route.ts`:
  - `POST /api/duplicates/{id}/keep`: writes a single-item `raw_scrapes` row, then runs clean and score for it (reusing `clean_raw_scrape` / `score_batch_from_scrape`), and marks it `kept`.
  - `POST /api/duplicates/{id}/discard`: marks it `discarded`. Classify then treats that place as `existing`, so it never reappears.

## 5. Frontend: reject writes place_id
`components/kanban/kanban-card.tsx:78-99` also upserts `{place_id, shop_name}` into `dnc_registry`. The settings DNC list shows `shop_name` when phone and domain are empty.

## 6. Backend tests (pytest, mocked Supabase and SerpApi, using the `test_scraper.py` / `test_finops.py` patterns)
- The loop stops at `target`.
- It respects `max_pages`.
- It stops cleanly when `reserve_serpapi_search` returns false.
- The cursor advances and is exhausted by a short page.
- It widens to areas after the base cursor is exhausted.
- Repeats within a run are dropped.
- Possible duplicates go to the table.
- Existing leads get `merge_lead_tags`.
- An empty SerpApi result does not trigger Selenium.
- `no_new` ends the run `done`.
- The cleaner writes the photo, cid and domain columns.

The SQL RPCs are tested against the local Supabase stack with psql fixtures, one case per verdict, including haversine and trigram.

## 7. UI: scrape form, run report, duplicates review (Sonnet · medium)
- **`components/forms/scrape-form.tsx`:** a "New leads wanted" select (10/20/40/60, default 20), plus a "SerpApi: X of 250 searches left this month · up to N searches" hint from the usage data. Disabled when 0 are left. `app/api/scrape/route.ts` passes `target`.
- **`components/jobs/active-jobs.tsx` and `scrape-progress-overlay.tsx`:** the report line "18 new · 12 already in CRM · 3 rejected/DNC · 2 duplicates · 2 to review · 3 searches", plus "areas: Indiranagar, Koramangala" and an "all areas exhausted" note.
- **Review duplicates** (admin only, a section on the Settings page): the pending candidate is shown side by side with the matched lead (name, address, phone, photo, distance, similarity), with Keep and Discard buttons.

## 8. UI: photos (Sonnet · medium)
- **New `components/leads/shop-avatar.tsx`:**
  - A plain `<img>` with `thumbnail_url`, falling back to `serpapi_thumbnail` and then to coloured initials (niche-based colour).
  - Uses `loading="lazy"`, `referrerPolicy="no-referrer"` and `onError` stepping down the fallbacks. Not `next/image`, which would need `remotePatterns` and would use Vercel image quota.
- **`kanban-board.tsx:101`:** the select adds `thumbnail_url, serpapi_thumbnail, data_cid, niche`; the `Lead` type is updated.
- **`kanban-card.tsx`:** a 48 px rounded photo beside the name.
- **`lead-details-modal.tsx`:** a wide header photo plus an "Open in Google Maps" link (`https://maps.google.com/?cid={data_cid}`, or a place_id search URL as fallback).

## Verification
- `pytest` (all old tests plus the new ones green). `black`.
- Frontend: `npx tsc --noEmit`, `npm run lint`, `npm run build`. Restore `frontend/AGENTS.md` afterwards.
- Apply the migration to the local stack. Run the backend locally against it with a **stubbed SerpApi** (a fixture of 3 fake pages, so no real searches are spent). Run 1 with target 20 gives 20 new. Run 2 gives the next 20 new, with existing count 0 and no repeats. A rejected lead does not come back. A near-duplicate fixture lands in Review.
- Playwright on the local stack:
  - The form shows the remaining searches.
  - Cards show photos, and a broken URL shows initials.
  - The modal shows the photo and the Maps link.
  - Admin Keep/Discard works.
  - A rep doesn't see the Review section.
- Apply the migration to the cloud DB. Push to `master`, then check the Render deploy (`/api/health/ready`) and the Vercel deploy. On the live site, do **one** real scrape (target 10), costing 1–2 SerpApi searches, only with your OK.
- Save this design as `docs/superpowers/specs/2026-12-10-phase1-smart-scraping-design.md`, mark Phase 1 done in the roadmap, and update `RUNBOOK.md` (monthly SerpApi budget, cursor reset, duplicates review).

## Changes made while building
- **Backlog (added):** when a page has more new businesses than the run's target, the extras are saved in `scrape_cursors.backlog` (base cursor) and used first by the next run, free and re-classified. Without this, a target of 10 would skip the other 10 new businesses on the page forever.
- `pipeline_runs.message` (added) holds the plain-language note ("Found 12 of 20 — monthly budget used up", "No new businesses left … all areas checked").
- `_SCRAPE_TIMEOUT` raised from 180 s to 300 s (up to 8 pages plus a one-off area lookup).
- Phone normalisation also strips an Indian trunk `0` (`098765 43210` → `9876543210`).

## Verification results (2026-12-10)
- `pytest`: 77 passed (52 existing plus 25 new in `backend/tests/test_smart_scrape.py`).
- SQL fixture test on the local stack: one correct verdict per case (DNC by place_id/phone, rejected by place_id/cid, existing, discarded candidate, duplicate by phone/domain, possible duplicate at 25 m / 100 % similarity, new). The budget RPC refuses past the cap and is not callable by `authenticated`.
- Local pipeline with stubbed SerpApi/LLM:
  - Run 1 (target 20): 20 new from 1 search.
  - Run 2, after rejecting one lead, DNC-ing another and resetting the cursor: 20 new, 18 existing, 1 rejected, 1 DNC, 2 searches.
  - Run 3 (target 10): 10 new, 1 possible duplicate held, 9 in backlog.
- Playwright: cards show photos and broken URLs show initials; the modal shows the banner plus the `maps.google.com/?cid=` link; the form shows "246 of 250 searches left · this run uses up to N"; admin Discard works; a rep sees no review section and the review route returns 403.
- Cloud DB: migration applied, and 20 of 20 existing shops back-filled with photos.
