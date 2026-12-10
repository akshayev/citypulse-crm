-- Phase 6: map and field visits.
--
-- * map_leads      — the leads a caller can see, with coordinates, for the map.
-- * visit_stops    — each person's planned visits for a day, in order.
-- * check_in_visit — records that a rep is at a shop, and how far away they
--                    were (from the phone's GPS), as a 'checkin' activity.
--
-- Idempotent: safe to run more than once.

-- ---------------------------------------------------------------------------
-- 1. Activity type for check-ins
-- ---------------------------------------------------------------------------
ALTER TABLE lead_activity DROP CONSTRAINT IF EXISTS lead_activity_type_check;
ALTER TABLE lead_activity ADD CONSTRAINT lead_activity_type_check CHECK (
    type IN ('note', 'status_change', 'pitch', 'assignment', 'call', 'whatsapp', 'visit',
             'snooze', 'checkin')
);

-- Today's date in India.
CREATE OR REPLACE FUNCTION _ist_today()
RETURNS date
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT (now() AT TIME ZONE 'Asia/Kolkata')::date
$$;

-- Great-circle distance in metres.
CREATE OR REPLACE FUNCTION _distance_m(lat1 float8, lng1 float8, lat2 float8, lng2 float8)
RETURNS float8
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
    SELECT 2 * 6371000 * asin(sqrt(
        power(sin(radians(lat2 - lat1) / 2), 2)
        + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)
    ))
$$;

-- ---------------------------------------------------------------------------
-- 2. visit_stops
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 3. map_leads — pins for the map. RLS applies (reps: own + unassigned).
--    Same filters as the Leads list; won/lost are left out unless asked for
--    (a status filter, or p_include_closed).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION map_leads(
    p_filters jsonb DEFAULT '{}'::jsonb,
    p_include_closed boolean DEFAULT false,
    p_limit integer DEFAULT 3000
)
RETURNS TABLE (
    id uuid,
    shop_name text,
    lat float8,
    lng float8,
    status lead_status,
    heat_score integer,
    assigned_to uuid,
    owner text,
    owner_name text,
    next_follow_up_at timestamptz,
    phone text,
    address text,
    city text,
    niche text,
    in_plan_today boolean
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    SELECT
        l.id,
        s.shop_name,
        s.lat_lng[0],
        s.lat_lng[1],
        l.status,
        l.heat_score,
        l.assigned_to,
        CASE WHEN l.assigned_to IS NULL THEN 'unassigned'
             WHEN l.assigned_to = auth.uid() THEN 'you'
             ELSE 'teammate' END,
        (SELECT p.full_name FROM profiles p WHERE p.id = l.assigned_to),
        l.next_follow_up_at,
        s.phone,
        s.address,
        s.city,
        s.niche,
        EXISTS (SELECT 1 FROM visit_stops v
                WHERE v.user_id = auth.uid() AND v.plan_date = _ist_today() AND v.lead_id = l.id)
    FROM _filtered_leads(coalesce(p_filters, '{}'::jsonb)) l
    JOIN cleaned_shops s ON s.place_id = l.place_id
    WHERE s.lat_lng IS NOT NULL
      AND (p_include_closed
           OR (jsonb_typeof(p_filters->'statuses') = 'array'
               AND jsonb_array_length(p_filters->'statuses') > 0)
           OR l.status NOT IN ('won', 'lost'))
    ORDER BY l.heat_score DESC NULLS LAST, l.id
    LIMIT least(greatest(coalesce(p_limit, 3000), 1), 5000)
$$;

-- ---------------------------------------------------------------------------
-- 4. Visit plan
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION _plan_date(p_date date)
RETURNS date
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
    v date := coalesce(p_date, _ist_today());
BEGIN
    IF v < _ist_today() - 1 OR v > _ist_today() + 30 THEN
        RAISE EXCEPTION 'Plans can be made for today and the next 30 days.' USING ERRCODE = '22023';
    END IF;
    RETURN v;
END;
$$;

-- plan_add — append leads to a day's plan. Leads the caller can't work are
-- skipped. Adding a pool lead doesn't claim it (checking in does).
CREATE OR REPLACE FUNCTION plan_add(p_leads uuid[], p_date date DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_date date := _plan_date(p_date);
    v_uid uuid := auth.uid();
    v_pos integer;
    v_have integer;
    v_new uuid[];
    v_added integer;
BEGIN
    IF v_uid IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to do that.' USING ERRCODE = '42501';
    END IF;
    IF p_leads IS NULL OR cardinality(p_leads) = 0 THEN
        RETURN 0;
    END IF;

    -- Workable leads not already in the plan, in the order given.
    SELECT array_agg(x.id ORDER BY x.ord) INTO v_new
    FROM (
        SELECT DISTINCT ON (u.id) u.id, u.ord
        FROM unnest(p_leads) WITH ORDINALITY AS u(id, ord)
        JOIN crm_leads l ON l.id = u.id
        WHERE _can_work_lead(l.assigned_to)
          AND NOT EXISTS (SELECT 1 FROM visit_stops v
                          WHERE v.user_id = v_uid AND v.plan_date = v_date AND v.lead_id = u.id)
        ORDER BY u.id, u.ord
    ) x;
    IF v_new IS NULL THEN
        RETURN 0;
    END IF;

    SELECT count(*), coalesce(max(position), 0) INTO v_have, v_pos
    FROM visit_stops WHERE user_id = v_uid AND plan_date = v_date;
    IF v_have + cardinality(v_new) > 25 THEN
        RAISE EXCEPTION 'A day''s plan holds up to 25 stops (% planned already).', v_have
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO visit_stops (user_id, lead_id, plan_date, position)
    SELECT v_uid, n.id, v_date, v_pos + n.ord
    FROM unnest(v_new) WITH ORDINALITY AS n(id, ord)
    ON CONFLICT (user_id, plan_date, lead_id) DO NOTHING;
    GET DIAGNOSTICS v_added = ROW_COUNT;
    RETURN v_added;
END;
$$;

CREATE OR REPLACE FUNCTION plan_remove(p_lead uuid, p_date date DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to do that.' USING ERRCODE = '42501';
    END IF;
    DELETE FROM visit_stops
    WHERE user_id = auth.uid() AND plan_date = _plan_date(p_date) AND lead_id = p_lead;
END;
$$;

-- plan_reorder — set the order of a day's stops (leads not listed keep their
-- relative order after the listed ones).
CREATE OR REPLACE FUNCTION plan_reorder(p_leads uuid[], p_date date DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_date date := _plan_date(p_date);
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to do that.' USING ERRCODE = '42501';
    END IF;
    WITH wanted AS (
        SELECT u.id, u.ord FROM unnest(coalesce(p_leads, '{}')) WITH ORDINALITY AS u(id, ord)
    ), ranked AS (
        SELECT v.id,
               row_number() OVER (ORDER BY w.ord NULLS LAST, v.position, v.created_at) AS pos
        FROM visit_stops v
        LEFT JOIN wanted w ON w.id = v.lead_id
        WHERE v.user_id = auth.uid() AND v.plan_date = v_date
    )
    UPDATE visit_stops v SET position = r.pos
    FROM ranked r WHERE r.id = v.id;
END;
$$;

-- visit_plan — the caller's stops for a day, in order, with the lead card.
-- RLS hides a lead a teammate has since claimed; those stops are counted in
-- `hidden` so the app can say so.
CREATE OR REPLACE FUNCTION visit_plan(p_date date DEFAULT NULL)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    WITH d AS (SELECT coalesce(p_date, _ist_today()) AS day),
    mine AS (
        SELECT v.* FROM visit_stops v, d
        WHERE v.user_id = auth.uid() AND v.plan_date = d.day
    ),
    shown AS (
        SELECT m.position, m.visited_at, l
        FROM mine m JOIN crm_leads l ON l.id = m.lead_id
    )
    SELECT jsonb_build_object(
        'date', (SELECT day FROM d),
        'stops', coalesce((
            SELECT jsonb_agg(jsonb_build_object(
                       'position', s.position,
                       'visited_at', s.visited_at,
                       'lead', _lead_card(s.l)
                   ) ORDER BY s.position)
            FROM shown s), '[]'::jsonb),
        'hidden', (SELECT count(*) FROM mine) - (SELECT count(*) FROM shown)
    )
$$;

-- ---------------------------------------------------------------------------
-- 5. check_in_visit
-- ---------------------------------------------------------------------------
-- Verified when the phone was within 150 m of the shop (more when the GPS
-- reading itself is rough, up to 300 m). A second check-in to the same lead
-- within 10 minutes returns the first one.
CREATE OR REPLACE FUNCTION check_in_visit(
    p_lead uuid,
    p_lat float8,
    p_lng float8,
    p_accuracy_m float8 DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_lead crm_leads%ROWTYPE;
    v_shop point;
    v_distance integer;
    v_verified boolean;
    v_recent jsonb;
    v_meta jsonb;
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to do that.' USING ERRCODE = '42501';
    END IF;
    IF p_lat IS NULL OR p_lng IS NULL OR p_lat NOT BETWEEN -90 AND 90 OR p_lng NOT BETWEEN -180 AND 180 THEN
        RAISE EXCEPTION 'That location isn''t valid.' USING ERRCODE = '22023';
    END IF;
    IF p_accuracy_m IS NOT NULL AND (p_accuracy_m < 0 OR p_accuracy_m > 5000) THEN
        RAISE EXCEPTION 'Your location isn''t accurate enough. Move outdoors or turn on precise location, then try again.'
            USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_lead FROM crm_leads WHERE id = p_lead FOR UPDATE;
    IF NOT FOUND OR NOT _can_work_lead(v_lead.assigned_to) THEN
        RAISE EXCEPTION 'Lead not found or not yours to update.' USING ERRCODE = '42501';
    END IF;

    SELECT a.meta INTO v_recent
    FROM lead_activity a
    WHERE a.lead_id = p_lead AND a.type = 'checkin' AND a.created_by = auth.uid()
      AND a.created_at > now() - interval '10 minutes'
    ORDER BY a.created_at DESC
    LIMIT 1;
    IF v_recent IS NOT NULL THEN
        RETURN v_recent || jsonb_build_object('repeat', true);
    END IF;

    SELECT s.lat_lng INTO v_shop FROM cleaned_shops s WHERE s.place_id = v_lead.place_id;
    IF v_shop IS NOT NULL THEN
        v_distance := round(_distance_m(p_lat, p_lng, v_shop[0], v_shop[1]));
        v_verified := v_distance <= greatest(150, least(coalesce(p_accuracy_m, 0), 300));
    ELSE
        v_verified := false;
    END IF;

    -- Claim it first if it's in the pool (the assignment trigger logs that).
    UPDATE crm_leads SET
        assigned_to = coalesce(assigned_to, auth.uid()),
        last_contacted_at = now()
    WHERE id = p_lead;

    v_meta := jsonb_build_object(
        'distance_m', v_distance,
        'accuracy_m', CASE WHEN p_accuracy_m IS NULL THEN NULL ELSE round(p_accuracy_m) END,
        'verified', v_verified,
        'lat', round(p_lat::numeric, 5),
        'lng', round(p_lng::numeric, 5)
    );
    -- clock_timestamp(): listed after the claim logged a moment ago in this transaction.
    INSERT INTO lead_activity (lead_id, type, content, meta, created_by, created_at)
    VALUES (p_lead, 'checkin', NULL, v_meta, auth.uid(), clock_timestamp());

    UPDATE visit_stops SET visited_at = now()
    WHERE user_id = auth.uid() AND lead_id = p_lead AND plan_date = _ist_today()
      AND visited_at IS NULL;

    RETURN v_meta || jsonb_build_object('repeat', false);
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION _ist_today() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _distance_m(float8, float8, float8, float8) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _plan_date(date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION map_leads(jsonb, boolean, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION plan_add(uuid[], date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION plan_remove(uuid, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION plan_reorder(uuid[], date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION visit_plan(date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION check_in_visit(uuid, float8, float8, float8) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION _ist_today() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION _distance_m(float8, float8, float8, float8) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION _plan_date(date) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION map_leads(jsonb, boolean, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION plan_add(uuid[], date) TO authenticated;
GRANT EXECUTE ON FUNCTION plan_remove(uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION plan_reorder(uuid[], date) TO authenticated;
GRANT EXECUTE ON FUNCTION visit_plan(date) TO authenticated;
GRANT EXECUTE ON FUNCTION check_in_visit(uuid, float8, float8, float8) TO authenticated;
