-- ==============================================================================
-- CityPulse CRM — Row Level Security Policies
-- Source: 03-Security-and-Compliance.md
-- ==============================================================================

-- Enable RLS on all tables
ALTER TABLE raw_scrapes ENABLE ROW LEVEL SECURITY;
ALTER TABLE cleaned_shops ENABLE ROW LEVEL SECURITY;
ALTER TABLE crm_leads ENABLE ROW LEVEL SECURITY;
ALTER TABLE dnc_registry ENABLE ROW LEVEL SECURITY;
ALTER TABLE daily_api_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE dlq_tasks ENABLE ROW LEVEL SECURITY;

-- ==============================================================================
-- ADMIN BYPASS: Users with role = 'admin' have full access
-- Trust ONLY app_metadata (server-set), NOT user_metadata (user-editable).
-- Admins are promoted out-of-band via the service role / Admin API.
-- ==============================================================================

-- Helper function to check admin status
CREATE OR REPLACE FUNCTION is_admin()
RETURNS BOOLEAN AS $$
BEGIN
    RETURN (
        COALESCE(
            auth.jwt() -> 'app_metadata' ->> 'role',
            ''
        ) = 'admin'
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Default new users to a non-privileged role in app_metadata so the role
-- model is explicit and cannot be self-escalated via user_metadata.
CREATE OR REPLACE FUNCTION set_default_app_role()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT (COALESCE(NEW.raw_app_meta_data, '{}'::jsonb) ? 'role') THEN
        NEW.raw_app_meta_data =
            COALESCE(NEW.raw_app_meta_data, '{}'::jsonb)
            || jsonb_build_object('role', 'sales_rep');
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS set_default_app_role_trigger ON auth.users;
CREATE TRIGGER set_default_app_role_trigger
    BEFORE INSERT ON auth.users
    FOR EACH ROW
    EXECUTE FUNCTION set_default_app_role();

-- ==============================================================================
-- CRM_LEADS: Core Kanban table
-- Sales reps: SELECT + UPDATE only their assigned leads
-- Admins: Full CRUD (bypass RLS)
-- ==============================================================================

-- Admins can do everything
DROP POLICY IF EXISTS "admin_full_access_crm_leads" ON crm_leads;
CREATE POLICY "admin_full_access_crm_leads"
    ON crm_leads
    FOR ALL
    TO authenticated
    USING (is_admin())
    WITH CHECK (is_admin());

-- Sales reps can view their assigned leads AND unassigned leads
DROP POLICY IF EXISTS "sales_select_assigned_leads" ON crm_leads;
CREATE POLICY "sales_select_assigned_leads"
    ON crm_leads
    FOR SELECT
    TO authenticated
    USING (assigned_to = auth.uid() OR assigned_to IS NULL);

-- Sales reps can update their assigned leads (move cards, add pitch scripts), AND claim unassigned leads
DROP POLICY IF EXISTS "sales_update_assigned_leads" ON crm_leads;
CREATE POLICY "sales_update_assigned_leads"
    ON crm_leads
    FOR UPDATE
    TO authenticated
    USING (assigned_to = auth.uid() OR assigned_to IS NULL)
    WITH CHECK (assigned_to = auth.uid());

-- ==============================================================================
-- RAW_SCRAPES: Only admins can insert/view raw scrape data
-- ==============================================================================

DROP POLICY IF EXISTS "admin_full_access_raw_scrapes" ON raw_scrapes;
CREATE POLICY "admin_full_access_raw_scrapes"
    ON raw_scrapes
    FOR ALL
    TO authenticated
    USING (is_admin())
    WITH CHECK (is_admin());

-- ==============================================================================
-- CLEANED_SHOPS: Admins full access, sales reps read-only
-- ==============================================================================

DROP POLICY IF EXISTS "admin_full_access_cleaned_shops" ON cleaned_shops;
CREATE POLICY "admin_full_access_cleaned_shops"
    ON cleaned_shops
    FOR ALL
    TO authenticated
    USING (is_admin())
    WITH CHECK (is_admin());

DROP POLICY IF EXISTS "sales_select_cleaned_shops" ON cleaned_shops;
CREATE POLICY "sales_select_cleaned_shops"
    ON cleaned_shops
    FOR SELECT
    TO authenticated
    USING (TRUE);  -- All authenticated users can view shops

-- ==============================================================================
-- DNC_REGISTRY: members read and add; admins remove through dnc_remove()
-- ==============================================================================

-- (No admin FOR ALL policy: removal only through dnc_remove(), Phase 9.)
DROP POLICY IF EXISTS "authenticated_select_dnc" ON dnc_registry;
CREATE POLICY "authenticated_select_dnc"
    ON dnc_registry
    FOR SELECT
    TO authenticated
    USING (TRUE);

-- Sales reps can insert into DNC (when rejecting a lead)
DROP POLICY IF EXISTS "sales_insert_dnc" ON dnc_registry;
CREATE POLICY "sales_insert_dnc"
    ON dnc_registry
    FOR INSERT
    TO authenticated
    WITH CHECK (TRUE);

-- ==============================================================================
-- DAILY_API_USAGE: Read for all authenticated, write for service role only
-- ==============================================================================

DROP POLICY IF EXISTS "authenticated_select_api_usage" ON daily_api_usage;
CREATE POLICY "authenticated_select_api_usage"
    ON daily_api_usage
    FOR SELECT
    TO authenticated
    USING (TRUE);

DROP POLICY IF EXISTS "admin_manage_api_usage" ON daily_api_usage;
CREATE POLICY "admin_manage_api_usage"
    ON daily_api_usage
    FOR ALL
    TO authenticated
    USING (is_admin())
    WITH CHECK (is_admin());

-- ==============================================================================
-- DLQ_TASKS: Admin only
-- ==============================================================================

DROP POLICY IF EXISTS "admin_full_access_dlq" ON dlq_tasks;
CREATE POLICY "admin_full_access_dlq"
    ON dlq_tasks
    FOR ALL
    TO authenticated
    USING (is_admin())
    WITH CHECK (is_admin());

-- ==============================================================================
-- PIPELINE_RUNS: any authenticated user can watch job status; backend (service
-- role) writes; admins full access.
-- ==============================================================================

ALTER TABLE pipeline_runs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "authenticated_select_pipeline_runs" ON pipeline_runs;
CREATE POLICY "authenticated_select_pipeline_runs"
    ON pipeline_runs
    FOR SELECT
    TO authenticated
    USING (TRUE);

DROP POLICY IF EXISTS "admin_full_access_pipeline_runs" ON pipeline_runs;
CREATE POLICY "admin_full_access_pipeline_runs"
    ON pipeline_runs
    FOR ALL
    TO authenticated
    USING (is_admin())
    WITH CHECK (is_admin());

-- ──────────────────────────────────────────────────────────────────────────
-- LEAD ACTIVITY (D1) — mirror crm_leads visibility (admin all; reps assigned/unassigned)
-- ──────────────────────────────────────────────────────────────────────────
ALTER TABLE lead_activity ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "activity_select_visible_leads" ON lead_activity;
CREATE POLICY "activity_select_visible_leads"
    ON lead_activity
    FOR SELECT
    TO authenticated
    USING (
        is_admin()
        OR EXISTS (
            SELECT 1 FROM crm_leads l
            WHERE l.id = lead_activity.lead_id
              AND (l.assigned_to = auth.uid() OR l.assigned_to IS NULL)
        )
    );

DROP POLICY IF EXISTS "activity_insert_visible_leads" ON lead_activity;
CREATE POLICY "activity_insert_visible_leads"
    ON lead_activity
    FOR INSERT
    TO authenticated
    WITH CHECK (
        created_by = auth.uid()
        -- Users may only add notes; system types come from the trigger / service role.
        AND type = 'note'
        AND (
            is_admin()
            OR EXISTS (
                SELECT 1 FROM crm_leads l
                WHERE l.id = lead_activity.lead_id
                  AND (l.assigned_to = auth.uid() OR l.assigned_to IS NULL)
            )
        )
    );

-- ──────────────────────────────────────────────────────────────────────────
-- SAVED FILTERS (D4) — each user manages only their own
-- ──────────────────────────────────────────────────────────────────────────
ALTER TABLE saved_filters ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "saved_filters_select_own" ON saved_filters;
CREATE POLICY "saved_filters_select_own"
    ON saved_filters FOR SELECT TO authenticated
    USING (user_id = auth.uid());

DROP POLICY IF EXISTS "saved_filters_insert_own" ON saved_filters;
CREATE POLICY "saved_filters_insert_own"
    ON saved_filters FOR INSERT TO authenticated
    WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "saved_filters_delete_own" ON saved_filters;
CREATE POLICY "saved_filters_delete_own"
    ON saved_filters FOR DELETE TO authenticated
    USING (user_id = auth.uid());

-- Pin search_path on SECURITY DEFINER helpers (mirrors migration 20261209000000)
ALTER FUNCTION is_admin() SET search_path = public;
ALTER FUNCTION set_default_app_role() SET search_path = public;


-- ==============================================================================
-- PHASE 5 (supabase/migrations/20261213000000_team.sql) — supersedes the above:
-- is_admin() now reads public.profiles (role + active), not the JWT, and every
-- member policy also requires is_member() (an active profile), so a role change
-- or deactivation takes effect on the next request. Reps see the shops behind
-- leads they can see, not every shop.
-- ==============================================================================
-- -- 2. Roles read from profiles
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION is_member()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND active)
$$;

CREATE OR REPLACE FUNCTION is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND active AND role = 'admin')
$$;

REVOKE EXECUTE ON FUNCTION is_member() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION is_member() TO authenticated, service_role;

ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON profiles FROM anon, authenticated;
GRANT SELECT (id, full_name, role, active) ON profiles TO authenticated;
GRANT ALL ON profiles TO service_role;

-- Teammates see each other's names; a deactivated user still sees their own row
-- (so the app can tell them why everything is empty).
DROP POLICY IF EXISTS profiles_select_members ON profiles;
CREATE POLICY profiles_select_members ON profiles
    FOR SELECT TO authenticated
    USING (id = (SELECT auth.uid()) OR (SELECT is_member()));

-- ---------------------------------------------------------------------------
-- 3. Policies: deactivated users see nothing; checks run once per query.
-- ---------------------------------------------------------------------------
-- crm_leads
DROP POLICY IF EXISTS admin_full_access_crm_leads ON crm_leads;
CREATE POLICY admin_full_access_crm_leads ON crm_leads
    FOR ALL TO authenticated
    USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

DROP POLICY IF EXISTS sales_select_assigned_leads ON crm_leads;
CREATE POLICY sales_select_assigned_leads ON crm_leads
    FOR SELECT TO authenticated
    USING ((SELECT is_member())
           AND (assigned_to = (SELECT auth.uid()) OR assigned_to IS NULL));

DROP POLICY IF EXISTS sales_update_assigned_leads ON crm_leads;
CREATE POLICY sales_update_assigned_leads ON crm_leads
    FOR UPDATE TO authenticated
    USING ((SELECT is_member())
           AND (assigned_to = (SELECT auth.uid()) OR assigned_to IS NULL))
    WITH CHECK ((SELECT is_member()) AND assigned_to = (SELECT auth.uid()));

-- cleaned_shops: reps see the shops behind leads they can see (teammates'
-- leads stay hidden, including their phone numbers).
DROP POLICY IF EXISTS admin_full_access_cleaned_shops ON cleaned_shops;
CREATE POLICY admin_full_access_cleaned_shops ON cleaned_shops
    FOR ALL TO authenticated
    USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

DROP POLICY IF EXISTS sales_select_cleaned_shops ON cleaned_shops;
CREATE POLICY sales_select_cleaned_shops ON cleaned_shops
    FOR SELECT TO authenticated
    USING ((SELECT is_member())
           AND EXISTS (SELECT 1 FROM crm_leads l
                       WHERE l.place_id = cleaned_shops.place_id
                         AND (l.assigned_to = (SELECT auth.uid()) OR l.assigned_to IS NULL)));

-- lead_activity
DROP POLICY IF EXISTS activity_select_visible_leads ON lead_activity;
CREATE POLICY activity_select_visible_leads ON lead_activity
    FOR SELECT TO authenticated
    USING ((SELECT is_admin())
           OR ((SELECT is_member())
               AND EXISTS (SELECT 1 FROM crm_leads l
                           WHERE l.id = lead_activity.lead_id
                             AND (l.assigned_to = (SELECT auth.uid()) OR l.assigned_to IS NULL))));

DROP POLICY IF EXISTS activity_insert_visible_leads ON lead_activity;
CREATE POLICY activity_insert_visible_leads ON lead_activity
    FOR INSERT TO authenticated
    WITH CHECK (created_by = (SELECT auth.uid())
                AND type = 'note'
                AND ((SELECT is_admin())
                     OR ((SELECT is_member())
                         AND EXISTS (SELECT 1 FROM crm_leads l
                                     WHERE l.id = lead_activity.lead_id
                                       AND (l.assigned_to = (SELECT auth.uid())
                                            OR l.assigned_to IS NULL)))));

-- dnc_registry
DROP POLICY IF EXISTS authenticated_select_dnc ON dnc_registry;
CREATE POLICY authenticated_select_dnc ON dnc_registry
    FOR SELECT TO authenticated USING ((SELECT is_member()));

DROP POLICY IF EXISTS sales_insert_dnc ON dnc_registry;
CREATE POLICY sales_insert_dnc ON dnc_registry
    FOR INSERT TO authenticated WITH CHECK ((SELECT is_member()));

-- saved_filters
DROP POLICY IF EXISTS saved_filters_select_own ON saved_filters;
CREATE POLICY saved_filters_select_own ON saved_filters
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()) AND (SELECT is_member()));

DROP POLICY IF EXISTS saved_filters_insert_own ON saved_filters;
CREATE POLICY saved_filters_insert_own ON saved_filters
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (SELECT auth.uid()) AND (SELECT is_member()));

-- pipeline_runs / daily_api_usage (read-only for the team)
DROP POLICY IF EXISTS authenticated_select_pipeline_runs ON pipeline_runs;
CREATE POLICY authenticated_select_pipeline_runs ON pipeline_runs
    FOR SELECT TO authenticated USING ((SELECT is_member()));

DROP POLICY IF EXISTS authenticated_select_api_usage ON daily_api_usage;
CREATE POLICY authenticated_select_api_usage ON daily_api_usage
    FOR SELECT TO authenticated USING ((SELECT is_member()));

-- Same rule as the policies, for the SECURITY DEFINER lead RPCs.
CREATE OR REPLACE FUNCTION _can_work_lead(p_assigned_to uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT auth.uid() IS NOT NULL
       AND is_member()
       AND (is_admin() OR p_assigned_to IS NULL OR p_assigned_to = auth.uid())
$$;

-- ==============================================================================
-- PHASE 6 (supabase/migrations/20261214000000_visits.sql): visit plans.
-- Each person sees and deletes their own stops; admins see everyone's.
-- Adding, reordering and check-ins go through SECURITY DEFINER functions that
-- check _can_work_lead(). map_leads() and visit_plan() run as the caller, so
-- lead RLS applies to them.
-- ==============================================================================
CREATE TABLE IF NOT EXISTS visit_stops (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     uuid NOT NULL DEFAULT auth.uid() REFERENCES profiles (id) ON DELETE CASCADE,
    lead_id     uuid NOT NULL REFERENCES crm_leads (id) ON DELETE CASCADE,
    plan_date   date NOT NULL DEFAULT _ist_today(),
    position    integer NOT NULL DEFAULT 0,
    visited_at  timestamptz,
    created_at  timestamptz NOT NULL DEFAULT now(),
    UNIQUE (user_id, plan_date, lead_id)
);
CREATE INDEX IF NOT EXISTS idx_visit_stops_user_day ON visit_stops (user_id, plan_date, position);
CREATE INDEX IF NOT EXISTS idx_visit_stops_lead ON visit_stops (lead_id);

ALTER TABLE visit_stops ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS visit_stops_select ON visit_stops;
CREATE POLICY visit_stops_select ON visit_stops
    FOR SELECT TO authenticated
    USING (((SELECT is_member()) AND user_id = (SELECT auth.uid())) OR (SELECT is_admin()));

DROP POLICY IF EXISTS visit_stops_delete_own ON visit_stops;
CREATE POLICY visit_stops_delete_own ON visit_stops
    FOR DELETE TO authenticated
    USING ((SELECT is_member()) AND user_id = (SELECT auth.uid()));

REVOKE ALL ON visit_stops FROM anon, authenticated;
GRANT SELECT, DELETE ON visit_stops TO authenticated;
GRANT ALL ON visit_stops TO service_role;

-- ==============================================================================
-- PHASE 7 (supabase/migrations/20261215000000_sales_analytics.sql): team settings.
-- Members read the one settings row; only set_leaderboard_visible() (admins)
-- changes it. sales_stats() and team_leaderboard() are SECURITY DEFINER and
-- scope the numbers themselves: reps get their own, the leaderboard needs an
-- admin or the shared switch.
-- ==============================================================================
CREATE TABLE IF NOT EXISTS team_settings (
    id                  boolean PRIMARY KEY DEFAULT true CHECK (id),
    leaderboard_visible boolean NOT NULL DEFAULT false,
    updated_at          timestamptz NOT NULL DEFAULT now(),
    updated_by          uuid REFERENCES profiles(id) ON DELETE SET NULL
);
INSERT INTO team_settings (id) VALUES (true) ON CONFLICT (id) DO NOTHING;

ALTER TABLE team_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS team_settings_select ON team_settings;
CREATE POLICY team_settings_select ON team_settings
    FOR SELECT TO authenticated
    USING ((SELECT is_member()));

-- Changed only through set_leaderboard_visible().
REVOKE ALL ON team_settings FROM PUBLIC, anon, authenticated;
GRANT SELECT ON team_settings TO authenticated;
GRANT ALL ON team_settings TO service_role;


-- ===========================================================================
-- Phase 8: scheduled scrapes (admins only). claim_due_schedules, claim_dlq_tasks
-- and dlq_fail_retry are service_role only; scrape_city_suggestions and
-- scrape_progress check is_admin() inside.
-- ===========================================================================
ALTER TABLE scrape_schedules ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS scrape_schedules_admin ON scrape_schedules;
CREATE POLICY scrape_schedules_admin ON scrape_schedules
    FOR ALL TO authenticated
    USING ((SELECT is_admin()))
    WITH CHECK ((SELECT is_admin()));

REVOKE ALL ON scrape_schedules FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON scrape_schedules TO authenticated;
-- Admins edit what the schedule is; the run bookkeeping is the backend's.
GRANT UPDATE (city, niche, target, days, run_at, enabled) ON scrape_schedules TO authenticated;
GRANT ALL ON scrape_schedules TO service_role;


-- ===========================================================================
-- Phase 9a: compliance. audit_log is append-only: rows arrive only through
-- _audit() (SECURITY DEFINER) and a trigger refuses any update or delete.
-- Do-Not-Contact rows are removed only through dnc_remove() (admin + reason).
-- ===========================================================================
ALTER TABLE audit_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS audit_log_admin_read ON audit_log;
CREATE POLICY audit_log_admin_read ON audit_log FOR SELECT TO authenticated USING ((SELECT is_admin()));
-- Append-only: rows arrive only through _audit(); nobody can change or remove them.
REVOKE ALL ON audit_log FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON audit_log TO authenticated, service_role;

DROP POLICY IF EXISTS admin_full_access_dnc ON dnc_registry;
REVOKE UPDATE, DELETE, TRUNCATE ON dnc_registry FROM authenticated, anon;
