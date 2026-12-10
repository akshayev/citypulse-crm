# CityPulse CRM Architecture

A sales CRM for a small team (3–10 people) selling to local businesses. A pipeline finds and scores businesses; reps work them by phone, WhatsApp and visits.

```mermaid
flowchart LR
    Browser["Next.js app (Vercel)<br/>proxy.ts auth · route handlers"]
    API["FastAPI (Render)<br/>pipeline · scheduler · reminders · team admin"]
    DB[("Supabase<br/>Postgres · Auth · Realtime · RLS")]
    Ext["SerpApi · Gemini / Groq · Web push"]

    Browser -- "reads and writes as the signed-in user (RLS)" --> DB
    Browser -- "/api/* with X-API-Key, server side" --> API
    DB -. "live lead changes" .-> Browser
    API -- "service role" --> DB
    API --> Ext
```

## The three parts

**Frontend (`frontend/`, Next.js 16, React 19).** Talks to Supabase directly with the user's session for everything a user may do, so Row-Level Security is the authorisation boundary. Its route handlers proxy only what needs a server secret: scraping, usage and metrics, message drafts, and team admin. TanStack Query holds server data, Zustand holds view state (search, filters, selection).

**Backend (`backend/`, Python 3.11, FastAPI).** Runs the pipeline in background tasks (at most three at once), the scheduler loop (scheduled scrapes, nightly retention), the retry worker for the dead-letter queue, follow-up reminders and team administration. It uses the service-role key and accepts calls only with `BACKEND_API_KEY`.

**Database (Supabase Postgres).** Holds the data and the rules. If something must be true whichever screen or script made the change, it is a constraint, trigger or `SECURITY DEFINER` function, not UI code.

## Pipeline: Bronze → Silver → Gold

| Layer | Table | Code | Does |
|---|---|---|---|
| Bronze | `raw_scrapes` | `scraper/` | Keeps the raw listing JSON (deleted after 90 days) |
| Silver | `cleaned_shops` | `ai_pipeline/cleaner.py` | Normalises phone and website, drops Do-Not-Contact and duplicate businesses, checks a Pydantic contract, records source and first-seen |
| Gold | `crm_leads` | `ai_pipeline/scorer.py` | Heat score and reasoning (Gemini, Groq as fallback), one lead per place |

`scrape_cursors` remembers how far each city and niche has been searched, so a run returns only new businesses. Likely duplicates go to `duplicate_candidates` for an admin to decide. Daily quotas are atomic database functions. A failed step is queued in `dlq_tasks` and claimed by one worker at a time with increasing delays.

## Rules enforced in the database

| Area | How |
|---|---|
| Access | `profiles` holds role and active flag; reps see their own leads and the unassigned pool; deactivated users see nothing |
| Lead work | `search_leads`, `today_queue`, `log_outcome`, `visit_plan`, assignment and analytics functions |
| Do-Not-Contact | A trigger adds a refusing business; removal is an admin function that requires a reason |
| Audit | `audit_log` is written by one function and refuses updates and deletes |
| Export | `export_leads` checks for an admin and logs in the same call |
| Retention | `run_retention()` (service role only), once a night |
| Source | A trigger keeps the first source and date through later re-scrapes |

## Delivery

GitHub Actions builds, runs the unit, backend, SQL security and browser tests (against a throwaway Supabase), then Vercel and Render deploy `master`. A new database is `project-docs/schema.sql` + `rls_policies.sql`; an existing one gets the files in `supabase/migrations/`.

Operations: [`project-docs/RUNBOOK.md`](project-docs/RUNBOOK.md). Why things are as they are: [`docs/superpowers/specs/`](docs/superpowers/specs/).
