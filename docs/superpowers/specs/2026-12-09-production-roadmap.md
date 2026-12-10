# CityPulse CRM: MVP to production-grade — analysis and roadmap

_Approved 2026-12-09. Each phase runs as its own plan → build cycle; this document is the source of truth for phase order._

## Context
The infrastructure work is finished: new Supabase project, Vercel and Render are live, keep-alive and keep-warm run, and the small audit items are fixed. The product itself is still an MVP. The user wants a deep analysis of UX, drawbacks and missing features, measured against comparable tools. After that we work in **plan → build** cycles, one phase at a time, and each phase gets a recommended **model + effort**.

User decisions (this session):
- **Users:** small team, 3–10 reps (plus admin).
- **Pain points:** looks dated and cluttered; too many clicks to work a lead; hard to find and track leads; slow, confusing screens; "the Kanban is not good for this".
- **Outreach:** phone calls, WhatsApp, in-person visits.
- **Devices:** both equally (desktop for planning, phone in the field).
- **Main screen:** **Today queue + lead list**; the Kanban stays only as an optional view.
- **UI foundation:** **shadcn/ui + clean light theme** (Linear/Attio feel) with a dark toggle.

## Analysis summary (evidence: 3 research passes, file:line in transcript)

**What's good, keep:** the scrape → clean → AI-score pipeline, heat score with reasoning, DNC registry, tags, notes timeline, realtime, RLS model, quota controls, health and keep-warm.

**Biggest drawbacks**
1. **No "who do I contact today".** There are no follow-ups, tasks, due dates, call outcomes or next-step enforcement, so leads go stale silently.
2. **Too many clicks for actions.** Phone numbers are plain text (no `tel:`/`wa.me`). The pitch is copy-only (the prompt already writes a WhatsApp message). The details modal is read-only (status can only change by dragging). Saved pitches are never shown, so regenerating spends quota.
3. **Can't find leads.**
   - Search, filters and counts only cover the 50 loaded leads (B7). The default sort is oldest-first, so new scrapes are invisible.
   - The search box reverts typing once `?q=` is in the URL (`dashboard/layout.tsx:56-61`).
   - Analytics and export are capped at about 1000 rows (B8).
4. **Silent ownership.** Moving or tagging a lead assigns it to you. RLS then hides it from teammates, and the owner is never shown. There's no assign/reassign, user management or roles UI, and signup is open.
5. **Confusing for reps.**
   - Reps see "New Scrape" and "Run your first scrape" but get a 403.
   - Analytics shows engineer jargon (Bronze/Silver, DLQ, LLM cost) to everyone.
   - "FIFO", `make seed` and dev-marketing copy on the landing page.
   - Load errors render as "empty pipeline".
6. **UI quality.**
   - Custom glass CSS sits outside Tailwind layers and overrides utilities (wrong radii and borders, spinners stuck at 20px).
   - The font is never loaded. There are four button styles.
   - Hot leads are red (same as errors and Lost).
   - Contrast fails AA, cards can't be opened by keyboard, and there are no ARIA tabs or labels.
   - Not usable on mobile: four fixed 320px columns, and the action bar overflows.
7. **No sales analytics.** No funnel over time, win rate, rep leaderboard, won/lost reasons, deal value or map.
8. **Pipeline gaps.**
   - B3: a DLQ retry doesn't continue the pipeline.
   - B15: re-scrape says "0 new" and overwrites the niche.
   - B16: `created_by` is never filled in.
   - B18: Selenium can't run in Docker.
   - No scheduled scrapes. Scrape quota isn't shown before running.
9. **Compliance (India).**
   - TRAI rules restrict telemarketing from personal mobiles.
   - WhatsApp policy forbids bulk or unsolicited automated messaging.
   - DPDP: store each record's source, minimise data, keep suppression permanent, audit exports.
   - Keep outreach manual and one-to-one, and turn "STOP" into DNC.

**Best patterns to adopt:**
- Close: Inbox, call outcomes, Cmd+K.
- HubSpot: task queue with "Start".
- Pipedrive: rotting deals, next-step enforcement, lost reasons.
- Attio: fast table plus board on the same views, inline edit, keyboard.
- LeadSquared: assignment rules by city with caps.
- Bigin: WhatsApp-first.
- D7 / audit tools: explain the score ("no website, 4.1★, 230 reviews").

## Roadmap (one plan → build cycle per phase)
Model guide:
- **Opus 5.5, high** for planning each phase and for DB/RLS/security/auth/workers.
- **Sonnet 5.5, high** for UI builds.
- **Sonnet 5.5, medium** for small fixes.
- Use max effort only for a final pre-launch review.

| # | Phase | Main contents | Plan | Build |
|---|---|---|---|---|
| 0 | **Stabilise today's app** | Bug fixes users feel now (detailed below) | done here | Sonnet 5.5 · medium |
| 1 | **Smart scraping, duplicates + photos** (user request; details below) | Every run returns only *new* businesses: continue from where the last run stopped, skip known/rejected/DNC ones, detect duplicates beyond `place_id`, SerpApi monthly budget guard, clear run report; store and show the Google Maps photo on every lead | Opus · high | Opus · high (backend/DB) then Sonnet · medium (photo UI) |
| 2 | **Design system + app shell** | shadcn/ui on Tailwind v4, light theme plus dark toggle (next-themes), real font via `next/font`; new shell: sidebar (Today, Leads, Board, Map, Analytics, Scrapes [admin], Settings) with active states, page titles, Cmd+K palette, mobile bottom nav; lead URLs `/dashboard/leads/[id]`; remove glass CSS | Opus · high | Sonnet · high |
| 3 | **Lead workspace + outreach** | Server-side `search_leads` / `lead_status_counts` RPCs (fixes B7/B8); leads table with saved views, filters, bulk actions and export of the current view; lead page with Call (`tel:`), WhatsApp (`wa.me`, E.164, pitch prefilled and editable, English/Hindi), Directions; status select; saved pitch shown; **outcome logger** (dispositions, required next follow-up); new fields `next_follow_up_at`, `last_contacted_at`, `lost_reason`, `deal_value`; new activity types call/whatsapp/visit; extended stages; score explanation | Opus · high | Opus · high (DB/RLS) then Sonnet · high (UI) |
| 4 | **Today queue** | Due/overdue follow-ups, callbacks, new hot leads, rotting leads; "Start" to step through with outcome logging, j/k keys, snooze; in-app notifications | Opus · high | Sonnet · high |
| 5 | **Team: users, roles, assignment** | `profiles` table; admin Users page (invite, change role, deactivate, close open signup); roles admin/manager/rep; owner shown everywhere; assign, reassign and bulk assign; auto-assign by city/niche round robin with daily caps; replace silent claim-on-action; RLS rework | Opus · high | Opus · high |
| 6 | **Field visits + map** | Leaflet + OpenStreetMap (free) using stored `lat_lng`; pins by score/status; "plan today's visits" by area; visit check-in activity | Opus · medium | Sonnet · high |
| 7 | **Sales analytics** | SQL stat RPCs; stage funnel, win rate by score band, city/niche breakdown, rep leaderboard, won/lost reasons, deal value, date range; move pipeline/cost metrics to an admin Scrapes page | Opus · medium | Sonnet · high |
| 8 | **Pipeline reliability + scheduled scrapes** | B3 continuation plus atomic DLQ claim; B16; B18 flag; city suggestions; scheduled/recurring scrapes per city (reusing the Phase 1 cursor) | Opus · high | Opus · high |
| 9 | **Compliance, quality, launch** | STOP → DNC, retention purge, source and date per record, export/assignment audit log, call-attempt caps; Vitest + Playwright E2E in CI, RLS tests, frontend Sentry, accessibility pass, virtualised tables; docs | Opus · high | Opus · high + final `/code-review high` |

Every phase goes: plan (spec in `docs/superpowers/specs/`), build, lint + tsc + build + pytest + Playwright on the local stack, push to `master`, verify the Vercel/Render deploy.

## Phase 0: Stabilise (build next; recommended **Sonnet 5.5 · medium**)
These fixes help now and survive the rebuild. They are all in `frontend/`. Before coding, read `node_modules/next/dist/docs/` per AGENTS.md.

1. **Search reverting typing:** `app/dashboard/layout.tsx:56-78`. Sync URL → store only on navigation (keyed on `searchParams` change from outside), never on store changes; keep the debounced store → URL write.
2. **Role-aware UI:** add a `useRole()` hook. It reads `user.app_metadata.role` via `lib/supabase/client.ts`; the session is already in the layout.
   - Hide "New Scrape" (`app/dashboard/page.tsx:42`) and Re-run (`components/jobs/active-jobs.tsx:149-161,372`) for reps.
   - The rep empty state (`components/kanban/kanban-board.tsx:273-302`) says "No leads yet; your admin runs scrapes" and drops the `make seed` copy.
   - Hide DNC delete for reps (`app/dashboard/settings/page.tsx:127-134`) and fix B2 by checking the deleted row count.
   - Analytics: hide the cost/DLQ/FinOps blocks for reps.
3. **Error states:** check `isError` in the board, DNC, activity, analytics and lead modal queries and show "Couldn't load, Retry" instead of empty/"not found". Add `app/dashboard/error.tsx`.
4. **CSS layering:** move `.glass-card`, `.glass-input`, `.btn-*`, `.spinner`, `.kanban-card`, `.heat-badge` in `app/globals.css` into `@layer components`. Remove the `--radius-lg/xl` overrides. Fix `bg-glass` (`kanban-board.tsx:366`).
5. **Find new leads:** default sort "Newest" (`store/kanban-store.ts:106`). "View leads" in `components/jobs/scrape-progress-overlay.tsx:193-195` sets sort Newest and clears filters. Rename FIFO to "Oldest".
6. **Small correctness items:**
   - Lowercase tags in bulk/filter (`bulk-toolbar.tsx:98-103`, `filters-panel.tsx:17-22`).
   - Rating 0 renders "0" (`kanban-card.tsx:208`).
   - Reset the modal tab per lead (`lead-details-modal.tsx:17`).
   - Overlay polling fallback when realtime is down.
   - Clickable `tel:` link on phone numbers (card and modal), a quick win ahead of Phase 2.

Reuse: `createRealtimeClient` / `createClient` (`lib/supabase/client.ts`), `useModalA11y`, `formatPhone` (`lib/utils.ts`), sonner toasts, React Query keys `["leads"]`.

## Phase 1 design outline: smart scraping, duplicates, photos (full plan in its own cycle)

**Facts checked in the live DB.** The one stored scrape has 20 results; Google Maps returns at most 20 per page and about 120 per query. Every result has:
- `thumbnail` (20/20) and `serpapi_thumbnail`
- `photos_link`
- `gps_coordinates`
- `data_cid`
- `phone`, `website`, `type`/`types`, `hours`

The response also includes `serpapi_pagination.next`. Today the scraper fetches page 1 only (`backend/scraper/serpapi_client.py:57-69`), so re-running the same city and niche returns the same 20 and reports "0 new" (B15).

**Interpretation of the request:** "20 per scrape" means the 20 results a run brings back. The goal: each run should deliver up to 20 businesses that are **new**: not already in the CRM, not rejected or DNC, and not duplicates. (Confirm when planning Phase 1.)

**Algorithm (per run, target `N` new, default 20)**
1. **Cursor.** A new table `scrape_cursors(city_norm, niche, query, next_start, exhausted, pages_fetched, last_run_at)` makes each run continue from where the last stopped. SerpApi's `start` offset is 0, 20, 40, …
2. **Fetch loop.** Fetch a page, then pre-filter it before the Silver stage:
   - Known `place_id` / `data_cid` (already in `cleaned_shops`).
   - Rejected/lost leads.
   - DNC by phone, domain **or `place_id`**. Add a `place_id` column to `dnc_registry`, so rejecting a business with no phone or website also blocks it permanently.
   - Fuzzy duplicates: normalised phone; website domain; name trigram similarity (`pg_trgm`) ≥ 0.8 within about 75 m using `gps_coordinates`.

   Keep the new ones. Stop when `N` new are collected, the page budget per run is used (default 3 pages = 3 SerpApi searches), or results run out.
3. **Widen when exhausted.** Once a query is exhausted (about 120 results), move to locality queries such as "salons in Indiranagar, Bengaluru". Localities come from a per-city list (seeded; optionally suggested once by Gemini) or a lat/lng grid (`ll=@lat,lng,14z`). Each locality gets its own cursor.
4. **Possible duplicates.** Rows that match fuzzily but not exactly are stored as `possible_duplicate_of`, for an admin "Review duplicates" list (merge or keep) instead of silent dropping.
5. **Budget guard.**
   - Track `serpapi_searches` per day and month in `daily_api_usage`, with a monthly cap (default 250 = free plan).
   - The scrape form shows the remaining monthly searches and pages per run.
   - Real zero-result responses don't trigger Selenium (part of B18).
6. **Run report.** `pipeline_runs` gains `new_count`, `existing_count`, `blocked_count`, `duplicate_count`, `searches_used`. The toast and Recent Jobs say "18 new · 12 already in CRM · 3 blocked · 2 duplicates · 2 searches used". Fixes B15; city/niche tags merge onto existing leads instead of being overwritten.

**Photos**
- Add columns to `cleaned_shops`:
  - `thumbnail_url`
  - `photos_link`
  - `data_cid` (for an "Open in Google Maps" link: `https://maps.google.com/?cid=…`)
  - `lat_lng` from `gps_coordinates` (needed by the Phase 6 map)
- Backfill the existing rows from `raw_scrapes`.
- Show the photo on each card/row and as a header image on the lead page. Use lazy loading and `referrerPolicy="no-referrer"`, with a fallback of initials plus a niche icon when the URL fails or expires.
- Recommended for reliability: copy each thumbnail into a public Supabase Storage bucket `shop-photos` at scrape time (about 20 KB each; the 1 GB free tier holds about 50k). Google-hosted URLs can expire. Decide during Phase 1 planning.
- A full photo gallery via `photos_link` costs one SerpApi search per lead. It would be on demand only, if at all.

## Verification
- `npx tsc --noEmit`, `npm run lint`, `npm run build` in `frontend/`. Restore `frontend/AGENTS.md` if `next dev` rewrites it.
- Playwright on the local Supabase stack (scratchpad `pw/*.mjs`):
  - Typing "salon" in search keeps every character.
  - A rep sees no scrape/re-run/DNC-delete controls and no cost blocks; an admin sees all of them.
  - A forced query failure shows the Retry state.
  - New-scrape leads appear at the top.
  - Sidebar and header radii and borders render correctly, checked by screenshot.
- `pytest` unchanged and green. Push to `master`, confirm the Vercel deploy, then smoke-test `/api/health` on the live site.

## Status
| Phase | Status |
|---|---|
| 0 Stabilise | done (75860bb) |
| 1 Smart scraping, duplicates + photos | done — see `2026-12-10-phase1-smart-scraping-design.md` (photos link to Google's URL, no storage copy) |
| 2 Design system + app shell | done — shadcn/ui + Tailwind v4 light/dark theme (follows the device), Geist font, sidebar + mobile bottom nav, Cmd+K palette, lead drawer, new admin **Scrapes** page, plain welcome page. Scope notes: Today, Leads and Map nav items arrive with Phases 4, 3 and 6 (no dead links); the `/dashboard/leads/[id]` lead page moved to Phase 3 (the drawer stands in until then) |
| 3 Lead workspace + outreach | done — see `2026-12-11-phase3-lead-workspace-design.md` |
| 4 Today queue + reminders | done — see `2026-12-12-phase4-today-queue-design.md` |
| 5 Team: users, roles, assignment | done — see `2026-12-13-phase5-team-design.md` |
| 6 Field visits + map | done — see `2026-12-14-phase6-map-visits-design.md` (also: installable full-screen app) |
| 7 Sales analytics | done — see `2026-12-15-phase7-sales-analytics-design.md` |
| 8 Pipeline reliability + scheduled scrapes | done — see `2026-12-16-phase8-pipeline-reliability-design.md` |
| 9 Compliance, quality, launch | 9a compliance done — see `2026-12-17-phase9-compliance-quality-design.md`; 9b quality and launch in progress |
