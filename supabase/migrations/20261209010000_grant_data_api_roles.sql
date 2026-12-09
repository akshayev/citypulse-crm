-- Newer Supabase projects no longer auto-grant table privileges to the Data API
-- roles, so PostgREST returns "permission denied" (42501) even for service_role.
-- Grant explicitly, least-privilege: the backend (service_role) gets full access;
-- signed-in users get DML that row-level security then restricts; anon gets none.
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

GRANT ALL ON
    cleaned_shops, crm_leads, daily_api_usage, dlq_tasks, dnc_registry,
    lead_activity, pipeline_runs, raw_scrapes, saved_filters
TO service_role;

GRANT SELECT, INSERT, UPDATE, DELETE ON
    cleaned_shops, crm_leads, daily_api_usage, dlq_tasks, dnc_registry,
    lead_activity, pipeline_runs, raw_scrapes, saved_filters
TO authenticated;

GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
