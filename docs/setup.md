# Setup

Needs Python 3.11, Node 24, a Supabase project (free tier is fine) and the [Supabase CLI](https://supabase.com/docs/guides/cli) 3.6 or newer. Docker is needed only for the local stack and the containers.

Never put secrets in chat, issues or commits. They go in the gitignored env files and the hosts' settings.

## 1. Create the Supabase project

1. [supabase.com/dashboard](https://supabase.com/dashboard) → New project. Save the database password in a password manager and wait for **Healthy**.
2. Collect:

| Value | Where |
|---|---|
| Project URL `https://<ref>.supabase.co` | Project Settings → API |
| `anon` and `service_role` keys | Project Settings → API Keys → **Legacy API Keys** (the backend pins `supabase-py 2.13.0`) |
| Session-pooler connection string | **Connect** → Session pooler (works over IPv4) |

## 2. Create the database

```bash
export SUPABASE_DB_URL='postgresql://postgres.<ref>:<password>@<pooler-host>:5432/postgres'
supabase db push --remote="$SUPABASE_DB_URL"
```

This applies everything in `supabase/migrations/`. Run it again after pulling new migrations.

## 3. Authentication settings

In the dashboard, under Authentication:

1. **Sign In / Providers**: Email enabled; **Allow new users to sign up** off (accounts are invite-only).
2. **URL Configuration**: Site URL is your web app's address; add `<address>/**` to the redirect URLs.
3. **Emails**: set up custom SMTP and paste `supabase/templates/invite.html` into the Invite user template. Steps are in [operations.md](operations.md#13-team-and-assignment).

## 4. Environment files

```bash
cp backend/.env.example backend/.env
cp frontend/.env.example frontend/.env.local
```

Each file explains its variables. `BACKEND_API_KEY` must be the same random value in both:

```bash
python -c "import secrets; print(secrets.token_urlsafe(32))"
```

Use `APP_ENV=development` locally and `APP_ENV=production` when deployed.

## 5. Run it

In containers (production builds):

```bash
make up        # backend :8000, web app :3000
```

Or directly, for development:

```bash
python3.11 -m venv .venv && . .venv/bin/activate
pip install -r backend/requirements-dev.txt
uvicorn backend.main:app --reload --port 8000     # from the repository root

cd frontend && npm install && npm run dev         # second terminal
```

## 6. First admin

Dashboard → **Authentication → Users → Add user** (your email and a password), then in the SQL Editor:

```sql
UPDATE profiles SET role = 'admin' WHERE email = 'you@example.com';
UPDATE auth.users
SET raw_app_meta_data = coalesce(raw_app_meta_data, '{}'::jsonb) || '{"role":"admin"}'
WHERE email = 'you@example.com';
```

Sign in, set your name under **Account**, and invite everyone else from **Team**.

## 7. Deploy

| Part | Host | Settings |
|---|---|---|
| Web app | Vercel | Root directory `frontend/`; variables from `frontend/.env.example` |
| Backend | Render web service (Python) | Build `pip install -r backend/requirements.txt`; start `uvicorn backend.main:app --host 0.0.0.0 --port $PORT`; variables from `backend/.env.example`, with `APP_ENV=production` and `CORS_ORIGINS` set to the web app |

`scripts/sync-render-env.sh` and `scripts/sync-vercel-env.sh` copy your local values to the hosts. Add the `SUPABASE_DB_URL` GitHub secret (`scripts/set-db-secret.sh`) so the keep-alive job can run.

## Troubleshooting

- **"Failed to fetch" on login, but Supabase is up:** your network may block `*.supabase.co`. Open `https://<ref>.supabase.co/auth/v1/health` in the browser to check. If blocked, set `NEXT_PUBLIC_SUPABASE_PROXY=true` and restart; the browser then goes through the app (`/supabase/*`). On Vercel the realtime socket is not proxied, so live updates fall back to refresh.
- **Backend answers 401:** `BACKEND_API_KEY` differs between the two sides.
