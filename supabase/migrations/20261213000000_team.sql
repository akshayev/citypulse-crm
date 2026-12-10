-- Phase 5: team — users, roles, assignment.
--
-- profiles            one row per user; the source of truth for role, active,
--                     the cities a rep covers and their daily auto-assign cap.
-- is_admin/is_member  read profiles (not the JWT), so a role change or a
--                     deactivation takes effect on the next request.
-- Lead ownership      assigned_at / assigned_via, explicit claim / release /
--                     assign, every change logged as an 'assignment' activity.
-- Auto-assignment     new leads go round robin to active reps covering the
--                     shop's city, up to each rep's daily cap.
-- Member admin        list_team / update_member for admins; role, deactivate
--                     and invite set-up run from the backend (service role)
--                     because they also change auth.users.

-- ---------------------------------------------------------------------------
-- 1. profiles
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS profiles (
    id          uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    full_name   text,
    email       text,
    role        text NOT NULL DEFAULT 'sales_rep',
    active      boolean NOT NULL DEFAULT true,
    cities      text[] NOT NULL DEFAULT '{}',
    daily_cap   integer NOT NULL DEFAULT 20,
    invited_by  uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at  timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT profiles_role_valid CHECK (role IN ('admin', 'sales_rep')),
    CONSTRAINT profiles_daily_cap_range CHECK (daily_cap BETWEEN 0 AND 200),
    CONSTRAINT profiles_name_len CHECK (full_name IS NULL OR char_length(full_name) <= 120),
    CONSTRAINT profiles_cities_max CHECK (cardinality(cities) <= 50)
);

-- Keep name and email in step with auth.users; the role is taken from
-- app_metadata only when the user is created (afterwards profiles leads).
CREATE OR REPLACE FUNCTION sync_profile_from_auth()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_name text := nullif(left(btrim(NEW.raw_user_meta_data->>'full_name'), 120), '');
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO profiles (id, email, full_name, role)
        VALUES (NEW.id, NEW.email, v_name,
                CASE WHEN NEW.raw_app_meta_data->>'role' = 'admin' THEN 'admin' ELSE 'sales_rep' END)
        ON CONFLICT (id) DO NOTHING;
    ELSIF NEW.email IS DISTINCT FROM OLD.email
       OR NEW.raw_user_meta_data IS DISTINCT FROM OLD.raw_user_meta_data THEN
        UPDATE profiles
        SET email = NEW.email,
            full_name = coalesce(v_name, full_name)
        WHERE id = NEW.id;
    END IF;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS sync_profile_from_auth_trigger ON auth.users;
CREATE TRIGGER sync_profile_from_auth_trigger
    AFTER INSERT OR UPDATE ON auth.users
    FOR EACH ROW EXECUTE FUNCTION sync_profile_from_auth();

-- Backfill every existing user. Banned users start deactivated.
INSERT INTO profiles (id, email, full_name, role, created_at)
SELECT u.id, u.email,
       nullif(left(btrim(u.raw_user_meta_data->>'full_name'), 120), ''),
       CASE WHEN u.raw_app_meta_data->>'role' = 'admin' THEN 'admin' ELSE 'sales_rep' END,
       coalesce(u.created_at, now())
FROM auth.users u
ON CONFLICT (id) DO NOTHING;

UPDATE profiles p SET active = false
FROM auth.users u
WHERE u.id = p.id AND u.banned_until > now();

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM auth.users)
       AND NOT EXISTS (SELECT 1 FROM profiles WHERE role = 'admin' AND active) THEN
        RAISE EXCEPTION 'Phase 5 backfill found no active admin; refusing to lock everyone out.';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2. Roles read from profiles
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

-- ---------------------------------------------------------------------------
-- 4. Lead ownership
-- ---------------------------------------------------------------------------
ALTER TABLE crm_leads
    ADD COLUMN IF NOT EXISTS assigned_at timestamptz,
    ADD COLUMN IF NOT EXISTS assigned_via text,
    ADD COLUMN IF NOT EXISTS assignment_notified_at timestamptz;

ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_assigned_via_valid;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_assigned_via_valid
    CHECK (assigned_via IS NULL OR assigned_via IN ('auto', 'admin', 'claim'));

-- Existing owners: when is unknown, so use the last change; never notify.
UPDATE crm_leads
SET assigned_at = coalesce(updated_at, created_at, now()),
    assignment_notified_at = now()
WHERE assigned_to IS NOT NULL AND assigned_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_crm_leads_auto_assigned
    ON crm_leads (assigned_to, assigned_at)
    WHERE assigned_via = 'auto';

CREATE INDEX IF NOT EXISTS idx_crm_leads_assignment_unnotified
    ON crm_leads (assigned_at)
    WHERE assignment_notified_at IS NULL AND assigned_via IN ('auto', 'admin');

-- The active rep who should get the next lead in p_city: covers the city, has
-- room under the daily cap (auto-assigned since midnight India time), fewest
-- today, then the one who got a lead longest ago. NULL when nobody fits.
CREATE OR REPLACE FUNCTION _pick_auto_rep(p_city text)
RETURNS uuid
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
    WITH day AS (
        SELECT (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata')
                AT TIME ZONE 'Asia/Kolkata') AS start
    )
    SELECT p.id
    FROM profiles p
    CROSS JOIN day
    CROSS JOIN LATERAL (
        SELECT count(*) FILTER (WHERE l.assigned_at >= day.start) AS today,
               max(l.assigned_at) AS last
        FROM crm_leads l
        WHERE l.assigned_to = p.id AND l.assigned_via = 'auto'
    ) t
    WHERE p.active
      AND p.role = 'sales_rep'
      AND lower(btrim(p_city)) = ANY (p.cities)
      AND t.today < p.daily_cap
    ORDER BY t.today, t.last NULLS FIRST, p.created_at, p.id
    LIMIT 1
$$;

REVOKE EXECUTE ON FUNCTION _pick_auto_rep(text) FROM PUBLIC, anon, authenticated;

-- BEFORE INSERT / UPDATE OF assigned_to: fill the ownership fields.
--   insert, no owner   → auto-assign by city (new leads only)
--   update, new owner  → assigned_at = now(); via from the calling RPC
--                        (citypulse.assign_via), else 'claim' when the caller
--                        takes it, else 'admin'
--   update, no owner   → released: fields cleared
CREATE OR REPLACE FUNCTION crm_leads_assignment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_via text := nullif(current_setting('citypulse.assign_via', true), '');
    v_city text;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.assigned_to IS NOT NULL THEN
            NEW.assigned_at := coalesce(NEW.assigned_at, now());
            NEW.assignment_notified_at := coalesce(NEW.assignment_notified_at, now());
        ELSIF coalesce(NEW.status, 'new') = 'new'
              -- An upsert of an existing place (re-score) also fires this; skip it.
              AND NOT EXISTS (SELECT 1 FROM crm_leads WHERE place_id = NEW.place_id) THEN
            SELECT nullif(btrim(s.city), '') INTO v_city
            FROM cleaned_shops s WHERE s.place_id = NEW.place_id;
            IF v_city IS NOT NULL THEN
                PERFORM pg_advisory_xact_lock(hashtext('citypulse.auto_assign'));
                NEW.assigned_to := _pick_auto_rep(v_city);
                IF NEW.assigned_to IS NOT NULL THEN
                    NEW.assigned_at := now();
                    NEW.assigned_via := 'auto';
                    NEW.assignment_notified_at := NULL;
                END IF;
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.assigned_to IS NOT DISTINCT FROM OLD.assigned_to THEN
        RETURN NEW;
    END IF;

    IF NEW.assigned_to IS NULL THEN
        NEW.assigned_at := NULL;
        NEW.assigned_via := NULL;
        NEW.assignment_notified_at := NULL;
    ELSE
        NEW.assigned_at := now();
        NEW.assigned_via := coalesce(v_via,
            CASE WHEN NEW.assigned_to = auth.uid() THEN 'claim' ELSE 'admin' END);
        -- Nobody needs telling about a lead they took or gave themselves.
        NEW.assignment_notified_at :=
            CASE WHEN NEW.assigned_via = 'claim' OR NEW.assigned_to = auth.uid()
                 THEN now() END;
        NEW.reminded_at := NULL;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_crm_leads_assignment ON crm_leads;
CREATE TRIGGER trg_crm_leads_assignment
    BEFORE INSERT OR UPDATE OF assigned_to ON crm_leads
    FOR EACH ROW EXECUTE FUNCTION crm_leads_assignment();

-- AFTER: one 'assignment' history entry per change.
-- meta: from, to (absent when released), via (auto | admin | claim | release),
-- city (auto). created_by: the caller, or the acting admin passed by the
-- backend (citypulse.actor, which wins); NULL for auto-assignment.
CREATE OR REPLACE FUNCTION log_lead_assignment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_via text;
    v_city text;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.assigned_via IS DISTINCT FROM 'auto' THEN
            RETURN NULL;
        END IF;
    ELSIF NEW.assigned_to IS NOT DISTINCT FROM OLD.assigned_to THEN
        RETURN NULL;
    END IF;

    v_via := CASE WHEN NEW.assigned_to IS NULL THEN 'release' ELSE NEW.assigned_via END;
    IF v_via = 'auto' THEN
        SELECT s.city INTO v_city FROM cleaned_shops s WHERE s.place_id = NEW.place_id;
    END IF;

    INSERT INTO lead_activity (lead_id, type, content, meta, created_by)
    VALUES (
        NEW.id, 'assignment', NULL,
        jsonb_strip_nulls(jsonb_build_object(
            'from', CASE WHEN TG_OP = 'UPDATE' THEN OLD.assigned_to END,
            'to', NEW.assigned_to,
            'via', v_via,
            'city', v_city)),
        CASE WHEN v_via = 'auto' THEN NULL
             ELSE coalesce(nullif(current_setting('citypulse.actor', true), '')::uuid,
                           auth.uid())
        END
    );
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_log_lead_assignment ON crm_leads;
CREATE TRIGGER trg_log_lead_assignment
    AFTER INSERT OR UPDATE OF assigned_to ON crm_leads
    FOR EACH ROW EXECUTE FUNCTION log_lead_assignment();

-- The lead card gains owner_name; internal bookkeeping stays out of it.
CREATE OR REPLACE FUNCTION _lead_card(l crm_leads)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    SELECT to_jsonb(l) - 'column_order' - 'reminded_at' - 'assignment_notified_at'
        || jsonb_build_object(
            'owner', CASE WHEN l.assigned_to IS NULL THEN 'unassigned'
                          WHEN l.assigned_to = auth.uid() THEN 'you'
                          ELSE 'teammate' END,
            'owner_name', (SELECT p.full_name FROM profiles p WHERE p.id = l.assigned_to),
            'cleaned_shops', (
                SELECT jsonb_build_object(
                    'shop_name', s.shop_name, 'phone', s.phone, 'website', s.website,
                    'address', s.address, 'city', s.city, 'niche', s.niche,
                    'rating', s.rating, 'review_count', s.review_count,
                    'thumbnail_url', s.thumbnail_url, 'serpapi_thumbnail', s.serpapi_thumbnail,
                    'data_cid', s.data_cid, 'lat_lng', s.lat_lng::text
                )
                FROM cleaned_shops s
                WHERE s.place_id = l.place_id
            )
        )
$$;

-- owner filter: me | unassigned | any | <user uuid>. A rep asking for a
-- teammate's uuid gets nothing, because RLS hides those leads anyway.
CREATE OR REPLACE FUNCTION _filtered_leads(p jsonb, p_use_status boolean DEFAULT true)
RETURNS SETOF crm_leads
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    WITH f AS (
        SELECT
            nullif(btrim(p->>'q'), '') AS q,
            nullif(regexp_replace(coalesce(p->>'q', ''), '\D', '', 'g'), '') AS qdigits,
            CASE WHEN p_use_status AND jsonb_typeof(p->'statuses') = 'array'
                      AND jsonb_array_length(p->'statuses') > 0
                 THEN ARRAY(SELECT jsonb_array_elements_text(p->'statuses'))::lead_status[]
            END AS statuses,
            coalesce(nullif(p->>'heat_min', '')::int, 0) AS heat_min,
            CASE WHEN jsonb_typeof(p->'tags') = 'array' AND jsonb_array_length(p->'tags') > 0
                 THEN ARRAY(SELECT lower(jsonb_array_elements_text(p->'tags')))
            END AS tags,
            nullif(btrim(p->>'city'), '') AS city,
            nullif(btrim(p->>'niche'), '') AS niche,
            nullif(p->>'due', '') AS due,
            coalesce(nullif(p->>'owner', ''), 'any') AS owner,
            CASE WHEN p->>'owner' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                 THEN (p->>'owner')::uuid
            END AS owner_id,
            -- End of today, India time, as a timestamptz.
            ((date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') + interval '1 day')
                AT TIME ZONE 'Asia/Kolkata') AS end_of_today
    ), fq AS (
        SELECT f.*,
               '%' || replace(replace(replace(f.q, '\', '\\'), '%', '\%'), '_', '\_') || '%' AS qlike
        FROM f
    )
    SELECT l.*
    FROM crm_leads l
    JOIN cleaned_shops s ON s.place_id = l.place_id
    CROSS JOIN fq
    WHERE (fq.statuses IS NULL OR l.status = ANY (fq.statuses))
      AND (fq.heat_min = 0 OR l.heat_score >= fq.heat_min)
      AND (fq.tags IS NULL OR l.tags && fq.tags)
      AND (fq.city IS NULL OR lower(s.city) = lower(fq.city))
      AND (fq.niche IS NULL OR lower(s.niche) = lower(fq.niche))
      AND (fq.q IS NULL
           OR lower(s.shop_name) LIKE lower(fq.qlike)
           OR lower(s.city) LIKE lower(fq.qlike)
           -- Phone match only for digit-only searches, so "Bakery 010" doesn't hit numbers.
           OR (fq.q !~ '[[:alpha:]]' AND length(fq.qdigits) >= 4
               AND regexp_replace(coalesce(s.phone, ''), '\D', '', 'g') LIKE '%' || fq.qdigits || '%'))
      AND (fq.owner = 'any'
           OR (fq.owner = 'me' AND l.assigned_to = auth.uid())
           OR (fq.owner = 'unassigned' AND l.assigned_to IS NULL)
           OR (fq.owner_id IS NOT NULL AND l.assigned_to = fq.owner_id))
      AND (fq.due IS NULL
           OR (fq.due = 'overdue' AND l.next_follow_up_at < now())
           OR (fq.due = 'today' AND l.next_follow_up_at < fq.end_of_today)
           OR (fq.due = 'week' AND l.next_follow_up_at < fq.end_of_today + interval '6 days')
           OR (fq.due = 'none' AND l.next_follow_up_at IS NULL
               AND l.status NOT IN ('won', 'lost')))
$$;

-- claim_lead — take an unassigned lead. Exactly one of two racing callers wins.
CREATE OR REPLACE FUNCTION claim_lead(p_lead uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_owner uuid;
    v_n integer;
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to do that.' USING ERRCODE = '42501';
    END IF;

    PERFORM set_config('citypulse.assign_via', 'claim', true);
    UPDATE crm_leads SET assigned_to = auth.uid()
    WHERE id = p_lead AND assigned_to IS NULL;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    PERFORM set_config('citypulse.assign_via', '', true);
    IF v_n > 0 THEN
        RETURN;
    END IF;

    SELECT assigned_to INTO v_owner FROM crm_leads WHERE id = p_lead;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Lead not found.' USING ERRCODE = 'P0002';
    END IF;
    IF v_owner = auth.uid() THEN
        RETURN;
    END IF;
    RAISE EXCEPTION 'A teammate already claimed this lead.' USING ERRCODE = 'P0001';
END;
$$;

-- release_lead — the owner (or an admin) puts a lead back in the pool.
CREATE OR REPLACE FUNCTION release_lead(p_lead uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_owner uuid;
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to do that.' USING ERRCODE = '42501';
    END IF;

    SELECT assigned_to INTO v_owner FROM crm_leads WHERE id = p_lead FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Lead not found.' USING ERRCODE = 'P0002';
    END IF;
    IF v_owner IS NULL THEN
        RETURN;
    END IF;
    IF v_owner <> auth.uid() AND NOT is_admin() THEN
        RAISE EXCEPTION 'You can only release your own leads.' USING ERRCODE = '42501';
    END IF;

    UPDATE crm_leads SET assigned_to = NULL WHERE id = p_lead;
END;
$$;

-- assign_leads — admins give leads to a teammate (p_to NULL = back to the pool).
CREATE OR REPLACE FUNCTION assign_leads(p_leads uuid[], p_to uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_n integer;
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can assign leads.' USING ERRCODE = '42501';
    END IF;
    IF coalesce(cardinality(p_leads), 0) = 0 THEN
        RETURN 0;
    END IF;
    IF cardinality(p_leads) > 500 THEN
        RAISE EXCEPTION 'Assign at most 500 leads at a time.' USING ERRCODE = '22023';
    END IF;
    IF p_to IS NOT NULL AND NOT EXISTS (SELECT 1 FROM profiles WHERE id = p_to AND active) THEN
        RAISE EXCEPTION 'That teammate is not active.' USING ERRCODE = '22023';
    END IF;

    PERFORM set_config('citypulse.assign_via', 'admin', true);
    UPDATE crm_leads SET assigned_to = p_to
    WHERE id = ANY (p_leads) AND assigned_to IS DISTINCT FROM p_to;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    PERFORM set_config('citypulse.assign_via', '', true);
    RETURN v_n;
END;
$$;

-- auto_assign_pool — run the auto-assignment rule over unassigned New leads,
-- hottest first. Returns how many were handed out.
CREATE OR REPLACE FUNCTION auto_assign_pool(p_limit integer DEFAULT 500)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    r record;
    v_rep uuid;
    v_n integer := 0;
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can hand out leads.' USING ERRCODE = '42501';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext('citypulse.auto_assign'));
    PERFORM set_config('citypulse.assign_via', 'auto', true);
    FOR r IN
        SELECT l.id, s.city
        FROM crm_leads l
        JOIN cleaned_shops s ON s.place_id = l.place_id
        WHERE l.assigned_to IS NULL
          AND l.status = 'new'
          -- only cities some active rep covers
          AND lower(btrim(s.city)) IN (
              SELECT unnest(p.cities) FROM profiles p WHERE p.active AND p.role = 'sales_rep')
        ORDER BY l.heat_score DESC NULLS LAST, l.created_at
        FOR UPDATE OF l SKIP LOCKED
    LOOP
        EXIT WHEN v_n >= least(greatest(coalesce(p_limit, 500), 1), 1000);
        v_rep := _pick_auto_rep(r.city);
        CONTINUE WHEN v_rep IS NULL;
        UPDATE crm_leads SET assigned_to = v_rep WHERE id = r.id AND assigned_to IS NULL;
        v_n := v_n + 1;
    END LOOP;
    PERFORM set_config('citypulse.assign_via', '', true);
    RETURN v_n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. Team admin
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION _normalize_cities(p_cities text[])
RETURNS text[]
LANGUAGE sql
IMMUTABLE
AS $$
    SELECT coalesce(array_agg(DISTINCT c ORDER BY c), '{}')
    FROM (SELECT lower(btrim(x)) AS c FROM unnest(coalesce(p_cities, '{}')) x) t
    WHERE c <> '' AND char_length(c) <= 80
$$;

-- list_team — everyone, with status and workload. Admins only.
CREATE OR REPLACE FUNCTION list_team()
RETURNS TABLE (
    id uuid, full_name text, email text, role text, active boolean,
    cities text[], daily_cap integer, status text,
    invited_at timestamptz, last_sign_in_at timestamptz, created_at timestamptz,
    open_leads bigint, auto_today bigint, won_this_month bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can see the team.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    WITH b AS (
        SELECT (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata')
                    AT TIME ZONE 'Asia/Kolkata') AS day_start,
               (date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata')
                    AT TIME ZONE 'Asia/Kolkata') AS month_start
    )
    SELECT p.id, p.full_name, coalesce(p.email, u.email)::text, p.role, p.active,
           p.cities, p.daily_cap,
           CASE WHEN NOT p.active THEN 'deactivated'
                WHEN u.email_confirmed_at IS NULL THEN 'invited'
                ELSE 'active' END,
           u.invited_at, u.last_sign_in_at, p.created_at,
           coalesce(w.open_leads, 0), coalesce(w.auto_today, 0), coalesce(w.won, 0)
    FROM profiles p
    JOIN auth.users u ON u.id = p.id
    CROSS JOIN b
    LEFT JOIN LATERAL (
        SELECT count(*) FILTER (WHERE l.status NOT IN ('won', 'lost')) AS open_leads,
               count(*) FILTER (WHERE l.assigned_via = 'auto' AND l.assigned_at >= b.day_start) AS auto_today,
               count(*) FILTER (WHERE l.status = 'won' AND l.closed_at >= b.month_start) AS won
        FROM crm_leads l
        WHERE l.assigned_to = p.id
    ) w ON true
    ORDER BY p.active DESC, (p.role = 'admin') DESC, lower(coalesce(p.full_name, p.email, u.email));
END;
$$;

-- update_member — cities covered and daily auto-assign cap. Admins only.
CREATE OR REPLACE FUNCTION update_member(p_id uuid, p_cities text[], p_daily_cap integer)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can change teammates.' USING ERRCODE = '42501';
    END IF;
    IF p_daily_cap IS NOT NULL AND (p_daily_cap < 0 OR p_daily_cap > 200) THEN
        RAISE EXCEPTION 'Daily limit must be between 0 and 200.' USING ERRCODE = '22023';
    END IF;

    UPDATE profiles
    SET cities = CASE WHEN p_cities IS NULL THEN cities ELSE _normalize_cities(p_cities) END,
        daily_cap = coalesce(p_daily_cap, daily_cap)
    WHERE id = p_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Teammate not found.' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

-- Backend-only (service role) member changes. p_actor is the signed-in admin
-- the request came from; it is re-checked here.
CREATE OR REPLACE FUNCTION _assert_admin(p_actor uuid)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF p_actor IS NULL OR NOT EXISTS (
        SELECT 1 FROM profiles WHERE id = p_actor AND role = 'admin' AND active
    ) THEN
        RAISE EXCEPTION 'Admin access required.' USING ERRCODE = '42501';
    END IF;
END;
$$;

-- After an invite: role, cities, cap, who invited them.
CREATE OR REPLACE FUNCTION member_setup(
    p_actor uuid, p_user uuid, p_full_name text, p_role text, p_cities text[], p_daily_cap integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM _assert_admin(p_actor);
    IF p_role NOT IN ('admin', 'sales_rep') THEN
        RAISE EXCEPTION 'Unknown role.' USING ERRCODE = '22023';
    END IF;
    UPDATE profiles
    SET full_name = coalesce(nullif(left(btrim(p_full_name), 120), ''), full_name),
        role = p_role,
        cities = _normalize_cities(p_cities),
        daily_cap = least(greatest(coalesce(p_daily_cap, 20), 0), 200),
        invited_by = p_actor,
        active = true
    WHERE id = p_user;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Teammate not found.' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION member_set_role(p_actor uuid, p_user uuid, p_role text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v profiles%ROWTYPE;
BEGIN
    PERFORM _assert_admin(p_actor);
    IF p_role NOT IN ('admin', 'sales_rep') THEN
        RAISE EXCEPTION 'Unknown role.' USING ERRCODE = '22023';
    END IF;
    IF p_actor = p_user THEN
        RAISE EXCEPTION 'You can''t change your own role.' USING ERRCODE = '42501';
    END IF;

    -- Serialise admin changes so two admins can't demote each other at once.
    PERFORM 1 FROM profiles WHERE role = 'admin' FOR UPDATE;
    SELECT * INTO v FROM profiles WHERE id = p_user FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Teammate not found.' USING ERRCODE = 'P0002';
    END IF;
    IF v.role = 'admin' AND p_role <> 'admin' AND NOT EXISTS (
        SELECT 1 FROM profiles WHERE role = 'admin' AND active AND id <> p_user
    ) THEN
        RAISE EXCEPTION 'CityPulse needs at least one admin.' USING ERRCODE = '42501';
    END IF;

    UPDATE profiles SET role = p_role WHERE id = p_user;
END;
$$;

-- Deactivate: open leads go to p_reassign_to (or the pool); won/lost leads stay
-- with them for the record. Devices stop getting reminders. Returns leads moved.
CREATE OR REPLACE FUNCTION member_deactivate(p_actor uuid, p_user uuid, p_reassign_to uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v profiles%ROWTYPE;
    v_n integer;
BEGIN
    PERFORM _assert_admin(p_actor);
    IF p_actor = p_user THEN
        RAISE EXCEPTION 'You can''t deactivate yourself.' USING ERRCODE = '42501';
    END IF;

    PERFORM 1 FROM profiles WHERE role = 'admin' FOR UPDATE;
    SELECT * INTO v FROM profiles WHERE id = p_user FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Teammate not found.' USING ERRCODE = 'P0002';
    END IF;
    IF v.role = 'admin' AND v.active AND NOT EXISTS (
        SELECT 1 FROM profiles WHERE role = 'admin' AND active AND id <> p_user
    ) THEN
        RAISE EXCEPTION 'CityPulse needs at least one admin.' USING ERRCODE = '42501';
    END IF;
    IF p_reassign_to IS NOT NULL AND (p_reassign_to = p_user OR NOT EXISTS (
        SELECT 1 FROM profiles WHERE id = p_reassign_to AND active
    )) THEN
        RAISE EXCEPTION 'Choose an active teammate to take the leads.' USING ERRCODE = '22023';
    END IF;

    UPDATE profiles SET active = false WHERE id = p_user;

    PERFORM set_config('citypulse.assign_via', 'admin', true);
    PERFORM set_config('citypulse.actor', p_actor::text, true);
    UPDATE crm_leads SET assigned_to = p_reassign_to
    WHERE assigned_to = p_user AND status NOT IN ('won', 'lost');
    GET DIAGNOSTICS v_n = ROW_COUNT;
    PERFORM set_config('citypulse.assign_via', '', true);
    PERFORM set_config('citypulse.actor', '', true);

    DELETE FROM push_subscriptions WHERE user_id = p_user;
    RETURN v_n;
END;
$$;

CREATE OR REPLACE FUNCTION member_reactivate(p_actor uuid, p_user uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM _assert_admin(p_actor);
    UPDATE profiles SET active = true WHERE id = p_user;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Teammate not found.' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

-- Leads auto-assigned or assigned by an admin since the last call, grouped by
-- owner, marked so each is announced once. Backend only.
CREATE OR REPLACE FUNCTION claim_new_assignments(p_now timestamptz DEFAULT now())
RETURNS TABLE (user_id uuid, lead_count bigint, lead_id uuid, shop_name text)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
    WITH picked AS (
        SELECT l.id
        FROM crm_leads l
        WHERE l.assignment_notified_at IS NULL
          AND l.assigned_via IN ('auto', 'admin')
          AND l.assigned_to IS NOT NULL
          AND l.assigned_at > p_now - interval '12 hours'
        FOR UPDATE SKIP LOCKED
    ), marked AS (
        UPDATE crm_leads l
        SET assignment_notified_at = p_now
        FROM picked
        WHERE l.id = picked.id
        RETURNING l.id, l.assigned_to, l.place_id, l.heat_score
    )
    SELECT m.assigned_to,
           count(*),
           (array_agg(m.id ORDER BY m.heat_score DESC NULLS LAST))[1],
           (array_agg(s.shop_name::text ORDER BY m.heat_score DESC NULLS LAST))[1]
    FROM marked m
    JOIN cleaned_shops s ON s.place_id = m.place_id
    JOIN profiles p ON p.id = m.assigned_to AND p.active
    GROUP BY m.assigned_to
$$;

-- ---------------------------------------------------------------------------
-- 6. Grants
-- ---------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION
    sync_profile_from_auth(), crm_leads_assignment(), log_lead_assignment(),
    _normalize_cities(text[]), _assert_admin(uuid),
    claim_lead(uuid), release_lead(uuid), assign_leads(uuid[], uuid),
    auto_assign_pool(integer), list_team(), update_member(uuid, text[], integer),
    member_setup(uuid, uuid, text, text, text[], integer),
    member_set_role(uuid, uuid, text), member_deactivate(uuid, uuid, uuid),
    member_reactivate(uuid, uuid), claim_new_assignments(timestamptz)
FROM PUBLIC, anon;

REVOKE EXECUTE ON FUNCTION
    sync_profile_from_auth(), crm_leads_assignment(), log_lead_assignment(),
    _assert_admin(uuid),
    member_setup(uuid, uuid, text, text, text[], integer),
    member_set_role(uuid, uuid, text), member_deactivate(uuid, uuid, uuid),
    member_reactivate(uuid, uuid), claim_new_assignments(timestamptz)
FROM authenticated;

GRANT EXECUTE ON FUNCTION
    claim_lead(uuid), release_lead(uuid), assign_leads(uuid[], uuid),
    auto_assign_pool(integer), list_team(), update_member(uuid, text[], integer)
TO authenticated;

GRANT EXECUTE ON FUNCTION
    _assert_admin(uuid),
    member_setup(uuid, uuid, text, text, text[], integer),
    member_set_role(uuid, uuid, text), member_deactivate(uuid, uuid, uuid),
    member_reactivate(uuid, uuid), claim_new_assignments(timestamptz)
TO service_role;
