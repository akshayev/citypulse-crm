# Phase 9: Compliance, quality, launch

## Why
This is the last roadmap phase. The CRM worked, but it didn't yet meet the data-protection basics the roadmap set (India's DPDP Act: suppression is permanent, each record has a source, exports are audited, and data is kept only as long as needed). It also had no automated safety net beyond backend pytest.

What we found:
- **Do-Not-Contact gaps:**
  - "Asked not to be contacted" in the outcome form, stage change or bulk move only set `lost_reason`. Only the board's Reject button wrote to `dnc_registry`, and it did so from the browser.
  - DNC removals weren't logged.
  - There was no way to add a number by hand.
- **No audit trail:** any user could export up to 5,000 leads, unlogged.
- **No retention:** raw Google Maps JSON was kept forever.
- **No source:** the lead page showed only "Added", and a re-scrape overwrote the run id.
- **No contact cap:** there was no count of calls/WhatsApp per lead.

## Decisions (the user's)
- **Retention:** trim raw data and also blank out leads lost more than 12 months ago.
- **Contact cap:** warn after 3 calls/WhatsApp in 7 days; admins can change the numbers.
- **Export:** admins only, every export logged.
- **CI:** full, meaning a real local Supabase, SQL security tests, unit tests, and a browser smoke test with accessibility checks.

## Approaches considered
1. **Enforce in Postgres; the UI only reflects it** (chosen). Triggers and SECURITY DEFINER functions put refusals on DNC, write the audit log and run retention. Nothing depends on the browser behaving, and every path (outcome form, stage change, bulk move, board) is covered at once.
2. **Enforce in the Next.js and FastAPI layers.** Easier to read, but every write path would need the same code, and direct PostgREST calls from the browser would bypass it.
3. **An external audit/retention service** (e.g. a log pipeline). Too much for a 3–10 person team, and it would need its own retention policy.

## Design: 9a compliance (`supabase/migrations/20261217000000_compliance.sql`)
- **`audit_log`:**
  - Append-only: rows arrive only through `_audit()`, and a trigger refuses UPDATE/DELETE, even for the service role.
  - Admins read it on `/dashboard/audit`, which is filterable by action and person and written as plain sentences.
  - Actor = `coalesce(citypulse.actor, auth.uid())`.
  - Covers: exports, DNC add/remove, erasures, lead deletes, bulk assignment, role changes, (de)activation, new accounts, settings and retention runs.
- **Do-Not-Contact:**
  - Trigger `trg_crm_leads_dnc_on_refusal` adds phone, domain and place id whenever `lost_reason` becomes `do_not_contact`, skipping shared hosts.
  - `dnc_add` (members), `dnc_remove` (admins, with a reason), `dnc_list` (search and paging).
  - Direct deletes are revoked.
- **Source:** `cleaned_shops.source / first_seen_at / first_seen_by` are kept by a BEFORE UPDATE trigger, so a re-scrape never overwrites them. `lead_compliance(lead)` feeds the lead page.
- **Contact cap:**
  - `team_settings.contact_cap / contact_window_days` (default 3 in 7), set via `set_contact_cap`.
  - `_recent_attempts(lead)` is included in `_lead_card`, so `search_leads`, `today_queue` and `visit_plan` carry it.
  - The UI asks for confirmation; the server never blocks.
- **Export:** `export_leads(p, p_limit)`, admins only. It returns a single jsonb array, so PostgREST's row cap doesn't apply, and writes the audit row in the same call.
- **Retention:** `run_retention(dry_run, now)`, service role only. The backend scheduler runs it once a day after 03:00 India time.
  - Deletes raw scrapes after 90 days, and runs/DLQ/duplicates/reminder logs after 180 days.
  - Blanks contact details and notes of leads lost more than 12 months ago and sets `anonymised_at`.
  - DNC and the audit log are never purged.
  - The pg_dump artifact retention drops from 14 to 7 days.
- **Erasure:** `forget_business(lead, reason)`, admins only, behind a typed-name confirmation. It deletes the lead, its history and the shop row, and keeps phone/domain/place id on DNC.
- **UI:**
  - The Call/WhatsApp guard (`useContactGuard`) covers lists, Today, the lead page and the pitch panel.
  - Lead page: DNC banner, tries chip, source line.
  - Settings: DNC section and a Data & privacy card (admins).
  - Audit log page, plus a public `/privacy` page linked from login.

## Builder's calls
- **DNC is per item:** one erased business writes up to three audit rows (phone, website, listing). Each sentence names which item it covers.
- **Generic shared hosts are refused** by `dnc_add` with a clear message. Use the phone number instead.
- **The privacy page is generic:** it names no company or contact address; the operator should add those (RUNBOOK §12).
- **Fresh-project path fixed:** `schema.sql` used `is_admin()` before defining it, and `rls_policies.sql` re-created policies `schema.sql` already made. A placeholder `is_admin()` and `DROP POLICY IF EXISTS` lines make `schema.sql` + `rls_policies.sql` build a new database again. Policies and columns match the migrated database.

## Verification (9a)
- **SQL:** 65 checks covering:
  - DNC from every path, `dnc_remove` admin-only and audited;
  - audit log append-only; export admin-only and logged;
  - retention deleting and blanking exactly the right rows and keeping DNC;
  - `forget_business`; contact cap; source kept on re-scrape.
- **pytest:** 127 (retention tick once a day; cleaner source mapping).
- **Playwright** (desktop and phone, light and dark, axe 0):
  - cap dialog on the 4th try;
  - DNC banner and disabled contact;
  - refusal → DNC; add/search/remove DNC with a reason;
  - cap setting; export logged; erase;
  - audit page and filter; rep restrictions; `/privacy` public.
- **Regressions:** phases 1–8, PWA, touch.

## Design: 9b quality and launch
- **SQL security tests** (`supabase/tests/`, `scripts/run_sql_tests.sh`): suites for team/RLS, lead work, visits, analytics, schedules/DLQ and compliance, plus a two-session race test. Each suite empties the app tables inside a rolled-back transaction and loads its own fixtures; non-local hosts are refused.
- **Vitest** for the pure helpers (date ranges, schedules, contact links, CSV and outcomes, compliance, error scrubbing); `typecheck` and `test` scripts.
- **Browser tests** (`frontend/e2e/`): admin, rep, phone (light and dark) and public flows with axe at serious/critical. The setup seeds its own users and 133 businesses with random passwords and refuses a hosted database.
- **CI:** an `e2e` job builds a throwaway Supabase from `schema.sql` + `rls_policies.sql`, so the fresh-project path is tested on every push.
- **Sentry** on the frontend, downloaded only when `NEXT_PUBLIC_SENTRY_DSN` is set. Query strings, cookies, headers and console breadcrumbs are stripped.
- **Long lists:** the leads list draws only rows near the screen once more than 100 are loaded, and loads the next page on scroll (the button stays).
- **`lead_filter_options()`** replaces the capped 1,000/2,000-row reads for city and niche suggestions.
- **Accessibility:** `jsx-a11y` recommended rules in lint, axe in CI.

## Verification (9b)
SQL 281 checks, Vitest 29, pytest 127, Playwright 17 (also rehearsed on a fresh CI-config stack with no backend), and deliberate browser and server errors reaching a stand-in Sentry endpoint without query strings or cookies.

## Review fixes (`20261218010000_compliance_fixes.sql`)
A high-effort review of all of Phase 9 led to:
- the Do-Not-Contact guard on every call link (board, map, visit plan, lead page), fresh data in a Today session, and no contact offered while the check is loading;
- earlier refusals added to Do-Not-Contact; list search accepts formatted numbers; websites with a query string match;
- accounts with audit entries can be deleted (`audit_log.actor` keeps the id without a foreign key);
- a reopened lead can be blanked again; session shortcut keys ignore the open warning;
- Sentry v11 collects by default, so every category is now switched off.
