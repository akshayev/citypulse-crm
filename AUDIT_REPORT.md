# CityPulse CRM — Production-Readiness Audit Report

Date: 2026-12-09 · Branch: `audit/production-hardening` · Baseline: `42fde54`
Method: static review (`CITYPAL_AUDIT.md`) + executed checks against a **local Supabase (Docker)** with schema, RLS and all migrations applied, and a headless-Chrome run of the UI (the Chrome extension wasn't connected). The original cloud Supabase project no longer resolves (NXDOMAIN), so nothing was tested against production data.

## Scorecard

| Area | Before | After | Evidence |
|---|---|---|---|
| Dependencies (frontend) | 13 vulns (1 critical: Next.js) | 0 | `npm audit --omit=dev` |
| Dependencies (backend) | unknown | **not audited** | `pip-audit` timed out (network) |
| Build / lint / types | not run | pass | `eslint`, `tsc`, `next build` |
| Backend tests | 42 pass | 48 pass | `pytest` |
| Access control | any user could scrape | admin-only (403 for reps) | verified live |
| Setup from scratch | docs failed | works | schema + RLS + 9 migrations applied cleanly |

## Verified working (local stack)
Login/logout redirects; anonymous `/dashboard` → `/login`; anonymous API routes → 401; Kanban board loads; drag between columns persists; search; filters toolbar present; CSV export downloads; analytics; settings (DNC list); account page; mobile 390px has no horizontal overflow; no console errors on any page; status changes write `lead_activity` rows; quota RPC works for signed-in users.

## Fixed in this branch

| ID | Issue | Fix | Verified |
|---|---|---|---|
| S1 | Any user could trigger scrapes | `/api/scrape` requires `app_metadata.role=admin` | admin 422 (validation), rep **403**, anon 401 |
| S2/S9 | Quota RPCs callable by anyone; no `search_path` | migration `20261209000000`: scraper RPC service-role only, Gemini RPC authenticated only, search_path pinned | grants queried in Postgres: anon denied on both |
| S5 | Default API key accepted unless `APP_ENV=production`; non-constant-time compare | `hmac.compare_digest`, startup warning, `APP_ENV` documented as required | unit tests |
| S6 | Hardcoded demo admin password | env var or random one-time value | seed run |
| S7 | Pitch route trusted client prompt fields | accepts only `leadId`, loads data under RLS | request body observed: `{leadId}` only |
| B1 | Reject button broken (cache key, errors, RLS, URL vs domain, no confirm) | rewritten; two-click confirm; normalised phone/domain | admin and rep rejects: status `lost`, lead claimed, DNC row stored normalised, `blocked_by` set |
| B4 | Pitch modal showed previous lead's text | remount per lead | error from lead 1 gone on lead 2 |
| New | LLM failure → silent empty pitch (SDK swallows errors, so Groq fallback never ran) | capture `onError`, throw on empty, show error | error now shown in modal |
| B9 | Migrations failed after `schema.sql` | made idempotent; docs say `--baseline` for new installs | schema + RLS + all 9 migrations applied with no errors |
| B10/B11 | `.env` path, missing `psycopg2` | path resolved from file; dependency added | — |
| Deps | Next.js critical CVE etc. | Next 16.5.1 + `npm audit fix` | audit 0 |
| B5 | Generated pitches were never saved | saved to `crm_leads.pitch_script` after generation (best effort; RLS decides who may) | tsc/eslint |
| B6 | Details modal read non-existent `business_status`/`raw_json`; `shop?.rating !== null` could crash | uses `is_active`, null-safe rating, dead raw-JSON block removed | tsc/eslint |
| B12 | Usage meter/fallback used server-local date, RPCs use DB (UTC) date | `_today_utc()` everywhere | unit test (IST edge) |
| B13 | Gemini quota consumed even when Gemini failed | backend refunds via service-role-only `refund_gemini_call()`; pitch route checks budget read-only (`gemini_quota_available`) and counts a call only after Gemini answers (migration `20261209020000`) | unit tests; grants queried on the live DB (`anon` none, `authenticated` check+count only, refund service-role only) |
| B14 | Zero search results reported as "scrape failed" | clear "No businesses found for X in Y" message | code |
| B17 | Phone shown in US format | Indian format (`98765 43210`, `+91 98765 43210`) | code |

## Still open (ranked)

**Before go-live**
1. **Cloud Supabase is unreachable** — restore/create the project, then run `schema.sql` → `rls_policies.sql` → `run_migrations.py --baseline` (then the new migration `20261209000000` must be applied, i.e. use `run_migrations.py` rather than baseline for it).
2. **Set `APP_ENV=production` and a strong `BACKEND_API_KEY`** on the backend host; rotate any keys that lived in local `.env` files.
3. **Real LLM keys**: pitch generation and scoring were not exercised end to end with Gemini/Groq.
4. **Run `pip-audit`** on a connected machine.
5. Signed-in users can still burn the shared Gemini quota by calling `increment_gemini_calls` directly (residual from S2). Fix: move the quota call to a service-role server path.

**Correctness / quality (not fixed)**
- Still open: B3 DLQ retry stops after one stage; B7/B8 search and analytics only cover loaded/capped rows; B15 re-scrape toast says "0 new leads" and Silver overwrites `city`/`niche`; B16 `created_by`/`blocked_by` not filled; B18 Selenium can't start in the Docker image (slow failures).
- New note: a user created through the Auth admin API had no `app_metadata.role` (the default-role trigger did not populate it). `is_admin()` only checks for `admin`, so no escalation, but the "sales_rep" default isn't being applied.
- S3/S4 (reps can read all phones, insert DNC rows, edit scores) are RLS design decisions left as is.
- Edge-runtime deprecation warning on `/api/generate-pitch`; no frontend tests; CI still uses unpinned `black`.

## Go-live checklist
- [ ] Supabase project restored; schema, RLS, migrations applied; at least one admin promoted via `app_metadata.role='admin'`
- [ ] Backend env: `APP_ENV=production`, strong `BACKEND_API_KEY`, `CORS_ORIGINS` = frontend URL, SerpApi/Gemini/Groq keys
- [ ] Frontend env: Supabase URL + anon key, `BACKEND_URL`, matching `BACKEND_API_KEY`, LLM keys
- [ ] `pip-audit` and `npm audit` clean on the deploy machine
- [ ] One real scrape → score → pitch smoke test as admin; reject + re-scrape confirms DNC block
- [ ] Backups workflow (`.github/workflows/backup.yml`) secrets configured

---

## Update 2026-12-09 (later): auth "Failed to fetch", provider checks, keep-alive

**Root cause of "Failed to fetch":** the Supabase project hostname (`ibayxzyxkybxjlpvgiwj.supabase.co`) no longer resolves (NXDOMAIN): a free project that is paused/deleted loses its DNS name, so every browser auth call fails. Not a code bug; login/signup work against a local Supabase.

**Done**
- Login, signup, forgot- and reset-password show a clear "Can't reach the authentication server" message (`frontend/lib/supabase/auth-errors.ts`). Forgot-password no longer claims "email sent" when the server is unreachable. Verified against the real dead host and a healthy local stack.
- New `GET /api/health` reports Supabase reachability (503 + hint when down) for uptime monitors.
- New `.github/workflows/keepalive.yml` (every 2 days) + RUNBOOK section. Needs the `SUPABASE_DB_URL` repo secret; without it both keep-alive and the daily backup silently skip (probably why the project went idle).
- Quota-RPC lock-down folded into `project-docs/schema.sql` / `rls_policies.sql`, so the documented new-install path (`schema` → `rls` → `--baseline`) now yields the locked-down grants (verified in Postgres). Earlier docs would have skipped it.

**Provider checks (live, one tiny request each)**
| Provider | Result |
|---|---|
| Gemini | key valid, `gemini-2.5-flash` exists and answers (200). Newer `gemini-3.5-flash` is available. Free-tier limits are not exposed via the API; check Google AI Studio → Usage. |
| Groq | key valid, but **`llama-3.3-70b-versatile` no longer exists (404)**, so the fallback was broken. Switched default to `openai/gpt-oss-120b` (valid JSON in the scorer's request shape, ~0.6 s). Free limits seen: 1000 requests/day, 8000 tokens/minute. |
| SerpApi | Free plan, 250 searches/month, all 250 left, account active. |

Caps: `MAX_SCRAPER_RUNS_PER_DAY=50` could use the whole monthly SerpApi allowance in 5 days; consider a lower cap. `MAX_GEMINI_CALLS_PER_DAY=1000` is likely above the real Gemini free limit, which is fine now that the Groq fallback works.

**Still needed from you:** restore/recreate the Supabase project, update the two local env files (`GROQ_MODEL` was already updated in them), set the `SUPABASE_DB_URL` GitHub secret.
