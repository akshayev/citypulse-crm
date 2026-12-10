# Setting up CityPulse CRM on a brand-new Supabase project

Use this when the old project is gone (paused/deleted/lost account). It is a fresh install.
**Never paste secrets into chat, issues or commits.** Keys go only into the gitignored env files.

## A. Create the project (supabase.com/dashboard)
1. New project, name `citypulse-crm`. Set a **database password** and save it in a password manager.
2. Choose the region nearest your users (e.g. Mumbai `ap-south-1`). Wait for status **Healthy**.

## B. Collect the values
| Value | Where |
|---|---|
| Project URL `https://<ref>.supabase.co` | Project Settings -> API |
| `anon` key and `service_role` key | Project Settings -> API Keys -> **Legacy API Keys** tab (JWT-style `eyJ...`) |
| Session-pooler DB URL | **Connect** button -> *Session pooler* (works over IPv4; the direct string is IPv6-only on the free plan) |

Use the **legacy JWT keys**: the backend pins `supabase-py 2.13.0` and the app was tested with them. The `service_role` key is a secret: backend only, never in the frontend.

## C. Create the database
In the dashboard open **SQL Editor -> New query** and run each file completely, in this order:
1. `project-docs/schema.sql`
2. `project-docs/rls_policies.sql`

Check: Table Editor lists `cleaned_shops`, `crm_leads`, `dnc_registry`, `profiles`, `team_settings`, `audit_log`, `pipeline_runs`, `scrape_schedules`, `lead_activity`, `daily_api_usage`, `dlq_tasks`; Database -> Replication has `crm_leads` and `pipeline_runs` under `supabase_realtime`.

Then record that all migrations are already included (these files contain them). From the repo root:
```bash
pip install -r backend/requirements.txt
SUPABASE_DB_URL='postgresql://postgres.<ref>:<password>@<pooler-host>:5432/postgres' \
  python scripts/run_migrations.py --baseline
SUPABASE_DB_URL='...same...' python scripts/run_migrations.py --status   # everything applied, 0 pending
```

## D. Authentication settings (Authentication menu)
1. **URL Configuration**: Site URL `http://localhost:3000`; Redirect URLs `http://localhost:3000/**`. Add your deployed frontend URL to both when you deploy.
2. **Providers -> Email**: enabled. Turn **Allow new users to sign up** off (accounts are invite-only).
3. **SMTP**: the built-in mailer only sends a few emails per hour. Set up custom SMTP so invites and password resets arrive (RUNBOOK has the Gmail steps); until then use **Copy invite link** on the Team page.

## E. Environment files
```bash
cp backend/.env.example backend/.env
cp frontend/.env.example frontend/.env.local
```
Fill both. `BACKEND_API_KEY` must be the same random value in both files (`python -c "import secrets; print(secrets.token_urlsafe(32))"`). Keep `APP_ENV=development` locally and set `APP_ENV=production` when deployed.

GitHub: repo Settings -> Secrets and variables -> Actions -> add `SUPABASE_DB_URL`. This switches on the keep-alive job that stops the free project from pausing. (The backup workflow stays disabled while the repository is public; see the RUNBOOK.)

## F. Check it works
```bash
# should print 200
curl -s -o /dev/null -w "%{http_code}\n" "$SUPABASE_URL/auth/v1/health" -H "apikey: <anon key>"
```
Run the app (`uvicorn backend.main:app --port 8000` from the repo root, `npm run dev` in `frontend/`) and open `http://localhost:3000/api/health` -> `{"status":"ok"}`.

## G. First admin
**Authentication -> Users -> Add user** (email and password), then in the SQL Editor:
```sql
UPDATE profiles SET role = 'admin' WHERE email = 'you@example.com';
UPDATE auth.users
SET raw_app_meta_data = COALESCE(raw_app_meta_data, '{}'::jsonb) || '{"role":"admin"}'
WHERE email = 'you@example.com';
```
Sign in and invite everyone else from **Team**. Optional demo data:
`DEMO_ADMIN_PASSWORD='<choose one>' python -m backend.scripts.seed`.

## Why free projects "die"
Free Supabase projects pause after about 7 days without activity and then lose their hostname, which shows up as "Failed to fetch" on login. Keep `keepalive.yml` enabled (needs the `SUPABASE_DB_URL` secret) and point an uptime monitor at `/api/health`.
