# CityPulse CRM — Ops Runbook

Operational reference for running CityPulse in production (managed container backend + Vercel frontend + Supabase). Keep this current as infrastructure changes.

---

## 1. Health & probes

| Probe | Endpoint | Meaning |
|-------|----------|---------|
| Liveness | `GET /api/health` | Process is up. Restart the container if this fails. |
| Readiness | `GET /api/health/ready` | `200` only when the DB is reachable **and** the DLQ worker has beaten within `DLQ_HEARTBEAT_MAX_AGE_SECONDS` (default 180s). Returns `503` otherwise — route traffic away. |

Wire your platform's health check to **`/api/health/ready`** (with a `failureThreshold ≥ 3` to tolerate a single transient flap), and the restart probe to `/api/health`.

Observability dashboards: `GET /api/metrics` (funnel %, cost/1k leads, Gemini-vs-Groq split) and `GET /api/dlq/status` (pending/retrying/failed + oldest age). Both require `X-API-Key`.

---

## 2. Error tracking (Sentry)

Sentry is **disabled unless `SENTRY_DSN` is set** — local/dev/CI never phone home.

### Backend (wired)
Set on the container host:
```
SENTRY_DSN=https://<key>@<org>.ingest.sentry.io/<project>
APP_ENV=production
SENTRY_TRACES_SAMPLE_RATE=0.1   # optional; keep low for free-tier budgets
```
Initialised in `backend/observability.py` (`init_sentry`), called from the app lifespan. Pipeline crashes are captured with `component=pipeline` and `run_id` tags (`backend/main.py`).

### Frontend (wired; add the DSN to switch it on)
1. In Sentry create a project of type **Next.js** and copy its DSN.
2. Vercel → the `citypulse-crm` project → **Settings → Environment Variables**: add `NEXT_PUBLIC_SENTRY_DSN` for Production.
3. **Redeploy** (the value is built into the app).

Optional, for readable stack traces: also set `SENTRY_AUTH_TOKEN`, `SENTRY_ORG` and `SENTRY_PROJECT`; the build then uploads source maps and deletes them from the output.

Code: `frontend/lib/sentry.ts`, `instrumentation-client.ts`, `instrumentation.ts` and the error boundaries. Query strings (which hold searches), cookies, headers and console breadcrumbs are removed before sending, and no tracing data is collected.

---

## 3. Backups & disaster recovery

### a) Supabase PITR (primary — enable in the dashboard)
Point-in-time recovery is the first line of defence. **Manual step (requires account access):**
- Supabase Dashboard → Project → **Database → Backups → Point in Time Recovery** → enable (paid tier).
- Confirm the retention window meets your RPO (e.g. 7 days).

### b) Logical `pg_dump` snapshots (secondary — currently DISABLED)
`.github/workflows/backup.yml` runs a daily `pg_dump` and uploads it as a build artifact. Artifacts are kept **7 days** (the retention promise in §12 covers backups too). **It is switched off** (`gh workflow disable backup.yml`) because this repo is public: workflow artifacts of a public repo are downloadable by any GitHub user and the dump contains the whole database (including `auth.users`). Re-enable (`gh workflow enable backup.yml`) only if the repo is private or the dump is encrypted before upload. **Requires a repo secret:**
- `SUPABASE_DB_URL` — the session-pooler connection string (`postgresql://postgres.<ref>:<pw>@aws-1-ap-southeast-1.pooler.supabase.com:5432/postgres`).
The workflow is a no-op (skips) if the secret is absent, so forks don't fail.

### c) Keep the free Supabase project from pausing
Free-tier projects are **paused after ~7 days of inactivity**; a paused project loses its hostname, so login/signup fail with "Failed to fetch" (the app now shows a clear message, and `GET /api/health` on the frontend reports `supabase: unreachable`).
- `.github/workflows/keepwarm.yml` pings the backend `/api/health/ready` (runs a DB query) and the frontend `/api/health` every 10 minutes — this keeps Render's free instance awake and counts as Supabase activity. No secrets needed.
- `.github/workflows/keepalive.yml` runs a direct query every 2 days using the `SUPABASE_DB_URL` secret (set it with `scripts/set-db-secret.sh`). **It fails (and GitHub emails you) if the secret is missing.**
- GitHub disables scheduled workflows after 60 days without repo commits — re-enable them in the Actions tab if that happens.
- If it already paused: Supabase Dashboard → project → **Restore project** (restorable for a limited window; after that only a backup download remains).
- Point an uptime monitor (e.g. UptimeRobot free) at `https://<frontend>/api/health` to be alerted.

### Restore drill (do this at least once)
```
# From a pg_dump artifact:
pg_restore --clean --if-exists -d "$SUPABASE_DB_URL" backup.dump
# Or, for PITR: use the dashboard "Restore" to a fresh project, then re-point env.
```

---

## 4. Secrets & key rotation (SOP)

Secrets live only in `backend/.env` (gitignored) and the host's env / Vercel project settings — **never** committed. Inventory:

| Secret | Where | Rotate by |
|--------|-------|-----------|
| `SUPABASE_SERVICE_ROLE_KEY` | backend env | Supabase → Settings → API → roll the service_role key; redeploy backend. |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Vercel env | Roll anon key; redeploy frontend. (Public by design — RLS is the boundary.) |
| `BACKEND_API_KEY` | backend env + Vercel (`BACKEND_API_KEY`) | Generate a strong value; update both sides together to avoid 401s. Prod refuses to boot with a placeholder. |
| `GEMINI_API_KEY` / `GROQ_API_KEY` / `SERPAPI_KEY` | backend env | Roll in the provider console; redeploy. |

Rotation cadence: quarterly, and immediately on any suspected leak. After rotating `BACKEND_API_KEY`, update frontend and backend in the **same** change window.

---

## 5. Smart scraping (Phase 1)

- **New-only runs.** The admin picks 10/20/40/60 *new* leads. A run continues from
  `scrape_cursors` (per city + niche + area), skips businesses already in the CRM,
  rejected (`lost`), on the DNC list (phone, domain or `place_id`) or duplicates
  (same phone/domain), and holds *possible* duplicates (≥ 80 % name similarity,
  ≤ 75 m apart) in `duplicate_candidates` for **Settings → Review duplicates**.
- **Backlog.** New businesses a page brought beyond the target are saved in the
  base cursor's `backlog` and used first by the next run, at no search cost.
- **Areas.** When "{niche} in {city}" is used up (~120 results), the run moves to
  `city_areas` ("{niche} in {area}, {city}"), suggested once by Groq/Gemini.
  Fix a bad list by editing / deleting rows in `city_areas` (`source='manual'`).
- **SerpApi budget.** Every page reserves one search via `reserve_serpapi_search`
  against `MAX_SERPAPI_SEARCHES_PER_MONTH` (default 250 = free plan); usage is in
  `daily_api_usage.serpapi_searches` and shown in the scrape form. A run stops
  cleanly when the month is used up. Raise the env var if you upgrade the plan.
- **Start a city over.** Exhausted cursors restart after
  `SCRAPE_CURSOR_RESET_DAYS` (default 30). To force it now:
  `delete from scrape_cursors where city_norm = 'kochi' and niche = 'salons';`
- **Run report.** `pipeline_runs` has `new_count`, `existing_count`,
  `rejected_count`, `dnc_count`, `duplicate_count`, `possible_duplicate_count`,
  `searches_used`, `areas_used`, `exhausted` and a plain `message`.

## 6. Lead workspace (Phase 3)

- **Search and counts** run in the database: `search_leads(jsonb)` and
  `lead_counts(jsonb)`. Both respect row-level security, so reps only see their
  own and unassigned leads. Filter keys are snake_case (`heat_min`).
- **Logging a contact** goes through `log_lead_outcome` (call / WhatsApp / visit).
  It claims an unassigned lead, writes the history entry and sets the next
  follow-up, which is required unless the lead is Won or Lost.
- **Lost always needs a reason** (`crm_leads` check constraint), whatever
  writes the row.
- **Add an outcome:** add it to `lib/leads/outcomes.ts` *and* to the allowed
  list in `log_lead_outcome` (new migration).
- **Add a lost reason:** `lib/leads/outcomes.ts` plus the
  `crm_leads_lost_reason_valid` constraint (new migration).
- **Add a stage:** `ALTER TYPE lead_status ADD VALUE` in its own migration,
  then `lib/leads/stages.ts` and the `--stage-*` colour in `app/globals.css`.

## 7. Today queue and reminders (Phase 4)

- **Buckets** come from `today_queue(jsonb)` (`"today"` is India time): overdue,
  due today, new hot leads (heat ≥ 70, mine or unassigned, top 10) and leads in
  an open stage with no follow-up. Admins can pass `{"scope":"team"}`.
- **Sender.** `backend/notifications/push.py` runs in the backend every
  `REMINDER_INTERVAL_SECONDS` (60). It sends follow-ups that came due in the
  last 12 hours, once each, and one summary per user between 09:00 and 13:00.
- **Render sleeps** when idle; `keepwarm.yml` pings it every 10 minutes. If
  GitHub delays that job, reminders can be a few minutes late.
- **Keys.** `VAPID_PUBLIC_KEY` + `VAPID_PRIVATE_KEY` on Render and
  `NEXT_PUBLIC_VAPID_PUBLIC_KEY` (the same public key) on Vercel. Without them
  reminders are off. Rotating the pair (`npx web-push generate-vapid-keys`)
  invalidates every device: each one must turn reminders on again.
- **A user gets nothing:** check Settings → Reminders on that device, then
  `select created_at, last_success_at, failures from push_subscriptions where
  user_id = '…';`. No rows: the device isn't subscribed. Send a test from
  Settings. A lead reminds only its owner (`assigned_to`).

## 8. Installed app (phones and desktop)

- **Installing.** Android: open the site in Chrome → ⋮ → **Install app** (or the
  in-app **Install app** button: Today card, the More sheet, Account). iPhone:
  Safari → Share → **Add to Home Screen**. The installed app opens with no
  browser bar.
- **"It opens with a Chrome bar."** That icon is an old *shortcut* (made before
  the app was installable, or with "Create shortcut"). Remove it from the Home
  Screen and install again as above.
- **iPhone login.** A Home Screen app keeps its own login, separate from Safari:
  people sign in once inside the app, then stay signed in (session cookie lasts
  400 days, refreshed automatically). Android shares Chrome's login.
- **Service worker** (`frontend/public/sw.js`, registered on every visit):
  pages always come from the network (a deploy is never hidden); build files
  under `/_next/static`, icons and splash images are cached after first use
  (cache `citypulse-static-v1`, capped at 400 files); with no connection pages
  show `public/offline.html`. API calls, Supabase and the backend are never
  cached. Changing caching rules: bump the cache names in `sw.js`.
- **Status bar / notch.** `viewport-fit=cover` plus `env(safe-area-inset-*)`
  padding (`.pt-safe`, `.pb-safe`, `.px-safe` in `globals.css`); theme colour is
  the top bar colour in light and dark. iPhone launch screens are
  `public/splash/*.png` (regenerate for new iPhone sizes and add them to
  `splashScreens()` in `app/layout.tsx`).

## 9. Map and field visits (Phase 6)

- **Map** (`/dashboard/map`): `map_leads()` returns the leads the caller can
  see that have coordinates (won/lost only on request), with the Leads filters.
  Tiles come from `tile.openstreetmap.org` under the OSM tile usage policy
  (attribution shown; fine for a small team; for heavy use switch the
  `TileLayer` URL in `components/map/lead-map.tsx` to a hosted provider).
- **Plans** (`visit_stops`): one row per person, day (India date) and lead; at
  most 25 a day, today to 30 days ahead. Adding a pool lead doesn't claim it;
  if a teammate claims it first, it drops out of the plan ("taken by a
  teammate"). **Best order** is nearest-first from the rep's location, then
  2-opt, in the browser (`lib/visits/route.ts`). The route opens in Google
  Maps, split into legs of 10 stops (Google takes 9 waypoints).
- **Check-in** (`check_in_visit`): takes a fresh GPS fix, stores a `checkin`
  activity with the distance to the shop's pin, and marks today's stop
  visited. *Verified* = within 150 m (up to 300 m when the phone reports rough
  accuracy); readings worse than 5 km are refused. A repeat within 10 minutes
  returns the first check-in. Checking in claims a pool lead. With location
  off, the rep can still log the visit (not verified).
- **Privacy:** the rep's position is stored only at check-in, rounded to 5
  decimals (about 1 m), on the lead's history. Nothing tracks reps otherwise.

## 10. Sales analytics (Phase 7)

- **Where the numbers come from:** `sales_stats(from, to, owner)` returns the
  whole Analytics page in one call; `team_leaderboard(from, to)` ranks the
  team. Both are `SECURITY DEFINER` and check the caller: reps always get
  their own numbers, whatever they pass; admins get everyone, or one person.
- **Rules** (also shown on the page under "How these numbers are counted"):
  - Dates are India-time days, both ends included; the deltas compare with the
    same number of days just before.
  - A win or loss counts for the lead's **owner**, on the day it **closed**
    (`closed_at`). Revenue is the deal value entered at Won.
  - Calls, WhatsApp, visits and check-ins count for **whoever logged them**.
  - Win rate = won ÷ (won + lost) of leads closed in the range.
  - "Led somewhere" = an interested-type outcome, or one that moved the lead
    past Contacted.
  - The funnel takes the leads that came in during the range (created; for
    one person, assigned to them) and the furthest stage each reached in its
    history. Any logged contact counts as Contacted.
- **Leaderboard sharing:** admins always see it. The **Show to reps** switch
  on the leaderboard (`team_settings.leaderboard_visible`, off by default)
  lets reps see it too. Names only; no emails.
- **Scraping costs and health** (AI budget, pipeline runs, retry queue) moved
  from Analytics to the bottom of the admin **Scrapes** page.
- Ranges are limited to 400 days. If the page is slow with a lot of history,
  check `EXPLAIN ANALYZE SELECT sales_stats(...)`; the range scans use
  `idx_lead_activity_actor_time`, `idx_lead_activity_type_time` and
  `idx_crm_leads_closed_at`.

## 11. Scheduled scrapes and retries (Phase 8)

- **Where:** Scrapes → **Scheduled scrapes** (admins only). Each schedule is a
  city, niche, size (10/20/40/60 new), weekdays and a time in India time. At
  most 20. Each run continues the same cursor as a manual scrape, so it only
  brings businesses new to the CRM; new leads are shared out by the usual
  auto-assign rules.
- **How it runs:** the backend's scheduler checks every minute
  (`SCHEDULE_INTERVAL_SECONDS`). `claim_due_schedules()` takes due rows and moves
  their `next_run_at` on in the same statement, so a schedule never runs twice,
  even with two backend instances. Keep-warm (GitHub Actions, every 10 min)
  keeps Render awake; `/api/health/ready` has a `scheduler` check.
- **When a run is skipped** (a `pipeline_runs` row with status `skipped`, the
  reason in `message`, and a push to admins):
  - the backend was asleep more than 6 hours past the time (it doesn't run late);
  - fewer than `SCHEDULE_BUDGET_RESERVE` (20%) of the month's SerpApi searches
    are left; with the default 250 that is 50, kept for manual scrapes;
  - today's `MAX_SCRAPER_RUNS_PER_DAY` is used up.
- **Notifications:** admins with notifications on get "Scheduled scrape: 14 new
  salons in Kochi", or a failed/skipped notice. Without VAPID keys nothing is sent.
- **Pause everything:** `update scrape_schedules set enabled = false;` (or turn
  each off on the page). Turning one back on works out its next run from now.
- **Who started a run:** `pipeline_runs.trigger` is `manual`, `schedule` or
  `retry`; `created_by` is the admin who clicked (set by the Next.js proxy from
  the signed-in user) or who made the schedule.
- **Retry queue (DLQ):** `claim_dlq_tasks()` hands each due task to one worker
  with a 15-minute lease (`dlq_tasks.locked_until`). If the backend dies mid-task,
  the task is picked up again when the lease ends instead of staying
  `retrying` forever. Failures back off 60 s, 120 s, 240 s … then `failed`
  (`dlq_fail_retry()`). A retried **clean** step now carries the run on to
  scoring and marks it done ("Recovered by automatic retry.").
- **Fallback scraper:** `ENABLE_SELENIUM_FALLBACK` is off. The Docker image has
  no Chrome, so a SerpApi outage goes straight to the retry queue with
  "SerpApi is unavailable … the fallback scraper is off".

## 12. Compliance: Do-Not-Contact, audit log, retention (Phase 9)

- **Do-Not-Contact (DNC):** `dnc_registry` holds normalised phones, website
  domains and Google place ids. A business on it is never scraped again (the
  cleaner checks it) and the app turns Call/WhatsApp off for it.
  - Choosing **"Asked not to be contacted"** from any path (outcome form, stage
    change, bulk move, board Reject) adds the business automatically
    (trigger `trg_crm_leads_dnc_on_refusal`) and clears its follow-up.
  - Anyone can add a number or website by hand: Settings → Do-not-contact list
    → **Add number or website** (`dnc_add`), e.g. after a "STOP" reply on
    WhatsApp. Shared hosts (Instagram, WhatsApp links…) are refused.
  - Only admins remove an entry, with a reason (`dnc_remove`). Direct deletes
    are revoked; every add and removal is in the audit log.
- **Erase request ("forget me"):** lead page → **Forget this business** (admins;
  type the name to confirm). `forget_business()` deletes the lead, its history
  and the business row, and keeps its name, phone, domain and place id on DNC
  ("Erasure request") so it is never scraped again; the audit log records the
  erasure. A raw copy in `raw_scrapes`
  ages out within 90 days; backups within 7.
- **Audit log** (`/dashboard/audit`, admins): exports, DNC adds/removals, erased
  businesses, deleted leads, bulk assignment, role changes, (de)activations, new
  accounts, settings and retention runs. Append-only: written only by
  `_audit()`; a trigger refuses any UPDATE/DELETE, even for the service role.
  Actor is `citypulse.actor` (set by the backend for admin actions) or the
  signed-in user; empty means CityPulse itself.
- **Export:** admins only. `export_leads()` returns at most 5,000 rows and writes
  the audit row (row count and filters) in the same call.
- **Contact warning:** reps confirm before a call/WhatsApp once a lead has had
  `contact_cap` tries in `contact_window_days` (default 3 in 7; Settings → Data
  & privacy). It is a warning, never a block.
- **Source of each business:** `cleaned_shops.source`, `first_seen_at`,
  `first_seen_by` and `first_seen_run_id` are set once and never overwritten by
  a re-scrape (trigger `trg_cleaned_shops_keep_first_seen`). The lead page shows
  "Found on Google Maps on …".
- **Retention** (`run_retention()`, service role only). The backend's scheduler
  runs it once a day after 03:00 India time (`team_settings.retention_last_run`
  makes it once a day across restarts):
  - deletes `raw_scrapes` older than 90 days;
  - deletes `pipeline_runs`, finished `dlq_tasks`, reviewed
    `duplicate_candidates` and `reminder_log` older than 180 days;
  - leads lost more than 12 months ago: blanks the shop's phone, website,
    address, coordinates and photos, the lead's notes and activity text, and sets
    `crm_leads.anonymised_at`. Name, city, niche, place id, stage, value and lost
    reason stay, so analytics and duplicate checks still work.
  - DNC and the audit log are never purged.
  - Dry run (counts only, changes nothing), as the service role:
    `select run_retention(true);`. Last run and counts: Settings → Data & privacy.
- **Privacy notice:** `/privacy` (public, linked from the login page). It is
  generic; add the operator's name and a contact address before relying on it.

## 13. Team and assignment (Phase 5)

- **Inviting.** Team → Invite teammate. Supabase emails a one-time link
  (`/auth/confirm` → `/welcome`, where they choose a password). If the email
  can't be sent, the account is still created and the admin gets a link to
  share instead. **Copy invite link** makes a new link for someone who hasn't
  joined; it replaces any earlier link. Links expire after 24 hours.
- **Email (Gmail SMTP).** Supabase's own mailer only manages a few emails an
  hour. To send from a Gmail address:
  1. Turn on 2-Step Verification for the Google account.
  2. Create an app password at <https://myaccount.google.com/apppasswords>.
  3. Supabase → Authentication → Emails → SMTP Settings: host `smtp.gmail.com`,
     port `465`, username = the Gmail address, password = the app password,
     sender email = the same address, sender name `CityPulse`.
  4. Authentication → Rate Limits: raise emails per hour (e.g. 30).

  Gmail allows about 500 emails a day. The invite email text is in
  `supabase/templates/invite.html` (paste it into Emails → Invite user).
- **Auth settings that must stay set** (Authentication → Sign In / Providers
  and URL Configuration): sign-ups **off**; Site URL
  `https://citypulse-crm.vercel.app`; redirect URLs include
  `https://citypulse-crm.vercel.app/**`; email OTP expiry 86400 s.
- **Roles.** Team → row menu → Make admin / Make sales rep. Takes effect on the
  next request (the database reads `profiles.role`; `app_metadata.role` is kept
  in step for the record).
- **Deactivating** moves the person's open leads to a teammate or the pool,
  keeps their won/lost leads under their name, deletes their reminder devices
  and bans the account. Reactivate undoes the ban; it doesn't move leads back.
- **Auto-assignment.** A new lead whose shop city is in a rep's cities goes to
  the active rep with the fewest auto-assigned leads today (India time), then
  the one who got a lead longest ago, up to their daily limit. Admins are never
  auto-assigned. Leftovers stay unassigned. **Hand out unassigned leads** runs
  the same rule over existing unassigned New leads. A rep gets a notification
  for leads given to them (by auto-assignment or an admin).
- **Locked out (no admin can sign in):** in the SQL Editor,
  `update profiles set role = 'admin', active = true where email = '…';`
  and `update auth.users set banned_until = null where email = '…';`.

## 14. Common incidents

| Symptom | First checks | Likely fix |
|---------|--------------|-----------|
| Readiness 503 | `checks` in the response; `/api/dlq/status` age; DB reachability | DB outage → wait/restore; `dlq_worker` or `scheduler` false → restart the service (a scheduled run in progress pauses the scheduler beat for up to ~25 min, which is allowed). |
| A schedule didn't run | Scrape history for a **Skipped** row and its reason; `select next_run_at, enabled from scrape_schedules` | Budget reserve / daily cap → wait for the reset or raise the cap; backend asleep → check keep-warm Actions; `next_run_at` null → the schedule is off. |
| Scrapes never finish | Active Jobs panel stage; backend logs; `run` row `status` | Stage timeout/quota → check `/api/metrics`, SerpApi/Gemini quota; failed runs auto-marked. |
| 429s on scrape/score | Expected under burst (global cap, see `config.py`) | Raise `SCRAPE_RATE_LIMIT` / `SCORE_RATE_LIMIT` if legitimately needed. |
| Pitch generation fails | Sentry; Vercel function logs | Gemini quota → Groq fallback should engage; check `NEXT_PUBLIC_GEMINI_DAILY_LIMIT`. |
| Board empty after deploy | RLS / auth | Confirm login + `run make seed` for demo data. |

## 15. Tests and CI

`.github/workflows/ci.yml` runs on pushes and pull requests to `master` (and pushes to `ci/**` branches, to try workflow changes):

| Job | Runs |
|---|---|
| `build` | lint, types, Vitest, production build |
| `python-backend` | Black, config check, pytest |
| `e2e` | a throwaway Supabase from `ci/supabase/config.toml`, built from `schema.sql` + `rls_policies.sql`; `scripts/run_sql_tests.sh`; Playwright + axe against the built app |

- A failed `e2e` run keeps the Playwright report and traces for 3 days (download the `playwright-report` artifact). Users and data in it are throwaway.
- **Changing the database:** add a migration, mirror it into `schema.sql` / `rls_policies.sql` (CI builds from these, so a miss shows up there), and add checks to a suite in `supabase/tests/`.
- Each SQL suite empties the app tables inside a rolled-back transaction. The runner refuses any host that isn't local.
- Local commands are in the README under Testing.
