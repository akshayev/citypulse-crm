# CityPulse CRM

[![CI](https://github.com/akshayev/citypulse-crm/actions/workflows/ci.yml/badge.svg)](https://github.com/akshayev/citypulse-crm/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

A sales CRM for a small team (3–10 reps) selling to local businesses. A pipeline finds businesses on Google Maps, cleans and compliance-filters them, scores each 0–100 with an LLM, and puts them in front of reps who work them by phone, WhatsApp and visits.

## What it does

**Finding leads**
- Manual or scheduled scrapes by city and niche that return only *new* businesses; likely duplicates go to an admin to decide
- Heat score and reasoning per lead (Gemini, Groq as fallback), within daily and monthly cost caps
- Failed steps retry from a dead-letter queue

**Working leads**
- Today queue of overdue and due follow-ups, hot new leads and leads with no next step
- Searchable list, Kanban board, map with visit planning and GPS check-in
- Outcome logging with a required next follow-up; WhatsApp drafts in English, Malayalam or Hindi
- Push reminders; installs as an app on phones and desktops

**Running the team**
- Invite-only accounts, admin and rep roles, round-robin assignment by city
- Sales analytics and an optional leaderboard
- Do-Not-Contact list, append-only audit log, data retention and erase requests

## Stack

| Part | Built with | Hosted on |
|---|---|---|
| Web app | Next.js 16, React 19, Tailwind 4, shadcn/ui, TanStack Query | Vercel |
| Backend | Python 3.11, FastAPI | Render |
| Database | Postgres with Row-Level Security, Auth, Realtime | Supabase |

## Layout

```
backend/
  main.py          app, middleware, background workers
  api/             HTTP routes
  pipeline/        run orchestration and retries
  scraper/         Bronze: collect listings
  ai_pipeline/     Silver and Gold: clean, score
  database/        data access
  notifications/   web push
  tests/
frontend/
  app/             routes
  components/      UI, by feature
  lib/             data access and domain logic
  tests/  e2e/     Vitest and Playwright
supabase/
  migrations/      the database definition
  tests/           SQL security tests
  templates/       auth emails
scripts/           ops helpers
docs/              setup, architecture, operations
```

## Getting started

[docs/setup.md](docs/setup.md) goes from an empty Supabase project to a running app.
Also: [architecture](docs/architecture.md) · [operations](docs/operations.md).

## Tests

```bash
pip install -r backend/requirements-dev.txt
make test                       # backend, lint, types, unit tests

supabase start                  # local database from the migrations
scripts/run_sql_tests.sh        # access rules and database functions
```

Browser tests run against the local stack only:

```bash
cd frontend
export NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:54321
export NEXT_PUBLIC_SUPABASE_ANON_KEY=<ANON_KEY from `supabase status -o env`>
npm run build
E2E_SERVICE_ROLE_KEY=<SERVICE_ROLE_KEY> npm run e2e
```

## License

[MIT](LICENSE)
