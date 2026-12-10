# Phase 8: Pipeline reliability + scheduled scrapes

## Why
- Every scrape used to be started by hand. Admins want new businesses for their cities to arrive on their own, without the SerpApi plan running out before the month ends.
- The pipeline also had reliability gaps:
  - **B3 (rest):** a retried clean step stopped at Silver, so its leads were never scored. The DLQ worker could also run a task twice, or leave it stuck in `retrying` after a crash.
  - **B16:** `created_by` was never filled.
  - **B18:** the Selenium fallback can't run in the Docker image.

## Decisions (the user's)
- **Schedule shape:** days of the week plus a time, in India time.
- **Budget:** keep a reserve. Scheduled runs are skipped once fewer than 20% of the month's searches are left, and the skip shows in run history.
- **Notifications:** admins get a push for every scheduled run (finished, failed or skipped). Reps get leads through the existing auto-assign rules.

## Approaches considered
1. **Scheduler inside the FastAPI backend** (chosen). A worker loop like the DLQ and reminder workers claims due rows atomically in Postgres. It reuses `_run_full_pipeline`, quotas and timeouts unchanged, and keep-warm already keeps Render awake.
2. **GitHub Actions cron calling `/api/scrape`.** Free and independent of Render sleeping, but:
   - it only runs at 5-minute granularity and often late;
   - schedules would be YAML instead of something admins edit;
   - per-schedule state would need its own table anyway.
3. **`pg_cron` + `pg_net` calling the backend.** Most precise, but it ties the schedule to Supabase extensions and puts the backend API key in the database. Rejected.

## Design
- **`scrape_schedules`** (admin-only RLS; at most 20; no exact duplicates):
  - A trigger keeps `next_run_at = _next_schedule_run(days, run_at, now())`, which is NULL while the schedule is off.
  - Admins may only update what the schedule *is* (column grants); the backend owns `last_*`.
- **`claim_due_schedules()`:**
  - Uses `FOR UPDATE SKIP LOCKED` and moves `next_run_at` on in the same statement, so a schedule never runs twice.
  - `missed` = more than 6 hours late. The run is then skipped, not run late.
- **Worker order:** missed → budget reserve (`max(3, ceil(cap × 0.2))`) → daily run cap → run the pipeline (`trigger='schedule'`, `schedule_id`, `created_by` = schedule owner). Then update the schedule's last result and notify the admins.
- **`pipeline_runs.trigger`:** `manual | schedule | retry`. New status `skipped`, with the reason in `message`.
- **DLQ:**
  - `claim_dlq_tasks()` takes due `pending` tasks plus `retrying` tasks whose lease expired, with a 15-minute lease.
  - `dlq_fail_retry()` books a failure atomically.
  - The clean payload carries `run_id`, so a successful clean retry scores the leads and marks the run done.
- **B16:** the Next.js proxy sets `requested_by` from the verified admin, and the backend stores it on the run and the raw scrape.
- **B18:** `ENABLE_SELENIUM_FALLBACK` (default off). Selenium is imported lazily.
- **Scrape form:**
  - A datalist of known cities (`scrape_city_suggestions`: leads, area lists, teammates' cities).
  - A progress line (`scrape_progress`: searched yet, areas left, used up).
- **UI:** a Scheduled scrapes card on Scrapes, above history:
  - List with on/off switch, edit and delete.
  - Dialog with city suggestions, niche, size, Mon–Sun chips with Every day / Weekdays, and a time.
  - A live estimate: "About 13 runs a month · up to 26 searches · 246 of 250 left".
  - History shows **Scheduled** / **Automatic retry** badges, **Skipped** with its reason, and "by {name}".

## Builder's calls
- **Monthly estimate:** days × 52 / 12 runs, times the pages a target may use (`max_pages_for`).
- **Scheduler liveness:** the beat may pause while a scheduled pipeline runs, so readiness allows the pipeline's timeouts plus 2 minutes.
- **Skipped runs** don't toast in the app (admins get a push). Failures and successes toast as before.

## Verification
- **SQL:** 37 checks and a two-session race test (only one session gets the schedule).
- **pytest:** 123 tests (scheduler, DLQ RPCs, clean-retry continuation, Selenium-off path, `requested_by`, readiness).
- **Local end to end:** the scheduler tick ran against the local DB and produced a done run, then a budget-reserve skip.
- **Playwright:** create, duplicate refusal, edit, pause, delete; history badges; form hints; phone and dark; axe 0; reps redirected.
