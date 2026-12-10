-- Phase 7: sales analytics.
--
-- sales_stats() returns every number on the Analytics page in one call;
-- team_leaderboard() ranks the team. Both are SECURITY DEFINER because they
-- aggregate across leads a rep can't open, so each one checks who is asking:
--   * reps always get their own numbers (leads they own, activity they logged);
--   * admins get everyone, or one teammate when p_owner is given;
--   * the leaderboard is admins-only unless an admin turns on
--     team_settings.leaderboard_visible.
--
-- Credit rules:
--   * a win or loss counts for the lead's owner, in the period it closed
--     (crm_leads.closed_at);
--   * effort (calls, WhatsApp, visits, check-ins) counts for whoever logged it,
--     when they logged it (lead_activity.created_by / created_at);
--   * win rate = won / (won + lost) for leads closed in the range.
-- Date ranges are India-time calendar dates, both ends included.

-- ---------------------------------------------------------------------------
-- 1. team_settings: one row of team-wide switches
-- ---------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------
-- 2. Indexes for the range scans
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_lead_activity_actor_time ON lead_activity (created_by, created_at);
CREATE INDEX IF NOT EXISTS idx_lead_activity_type_time ON lead_activity (type, created_at);
CREATE INDEX IF NOT EXISTS idx_crm_leads_closed_at ON crm_leads (closed_at) WHERE closed_at IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 3. Helpers
-- ---------------------------------------------------------------------------

-- Did this call / WhatsApp / visit lead somewhere? An interested-type outcome,
-- or one that moved the lead forward past Contacted (a first "no answer" that
-- only moves New -> Contacted doesn't count; Lost never does).
CREATE OR REPLACE FUNCTION _is_positive_outcome(p_meta jsonb)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT coalesce(p_meta->>'outcome', '') IN
               ('interested', 'meeting_booked', 'replied_interested', 'met_interested')
        OR (p_meta->>'status_to' = ANY (enum_range(NULL::lead_status)::text[])
            AND p_meta->>'status_from' = ANY (enum_range(NULL::lead_status)::text[])
            AND p_meta->>'status_to' <> 'lost'
            AND (p_meta->>'status_to')::lead_status > 'contacted'::lead_status
            AND (p_meta->>'status_to')::lead_status > (p_meta->>'status_from')::lead_status)
$$;

-- The India-time day, or the Monday of its week, that a moment falls in.
CREATE OR REPLACE FUNCTION _ist_bucket(p_at timestamptz, p_unit text)
RETURNS date
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT CASE WHEN p_unit = 'week'
                THEN date_trunc('week', p_at AT TIME ZONE 'Asia/Kolkata')::date
                ELSE (p_at AT TIME ZONE 'Asia/Kolkata')::date END
$$;

-- Results and effort for one period [p_t0, p_t1). p_owner NULL = everyone.
CREATE OR REPLACE FUNCTION _sales_kpis(p_owner uuid, p_t0 timestamptz, p_t1 timestamptz)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT jsonb_build_object(
        'won', c.won,
        'lost', c.lost,
        'revenue', c.revenue,
        'avg_deal', c.avg_deal,
        'win_rate', CASE WHEN c.won + c.lost > 0
                         THEN round(c.won::numeric / (c.won + c.lost), 4) END,
        'avg_days_to_close', c.avg_days,
        'new_leads', n.new_leads,
        'attempts', x.attempts,
        'positive', x.positive
    )
    FROM (
        SELECT count(*) FILTER (WHERE l.status = 'won') AS won,
               count(*) FILTER (WHERE l.status = 'lost') AS lost,
               coalesce(sum(l.deal_value) FILTER (WHERE l.status = 'won'), 0) AS revenue,
               round(avg(l.deal_value) FILTER (WHERE l.status = 'won' AND l.deal_value IS NOT NULL), 2)
                   AS avg_deal,
               round((avg(extract(epoch FROM l.closed_at - l.created_at) / 86400)
                          FILTER (WHERE l.status = 'won'))::numeric, 1) AS avg_days
        FROM crm_leads l
        WHERE l.closed_at >= p_t0 AND l.closed_at < p_t1
          AND (p_owner IS NULL OR l.assigned_to = p_owner)
    ) c,
    (
        SELECT count(*) AS new_leads
        FROM crm_leads l
        WHERE CASE WHEN p_owner IS NULL
                   THEN l.created_at >= p_t0 AND l.created_at < p_t1
                   ELSE l.assigned_to = p_owner AND l.assigned_at >= p_t0 AND l.assigned_at < p_t1
              END
    ) n,
    (
        SELECT count(*) AS attempts,
               count(*) FILTER (WHERE _is_positive_outcome(a.meta)) AS positive
        FROM lead_activity a
        WHERE a.type IN ('call', 'whatsapp', 'visit')
          AND a.created_at >= p_t0 AND a.created_at < p_t1
          AND (p_owner IS NULL OR a.created_by = p_owner)
    ) x
$$;

-- Top 10 cities or niches (by revenue, then wins, then leads) plus "Other".
-- Leads counted: open leads in scope plus those closed in the range.
CREATE OR REPLACE FUNCTION _sales_breakdown(p_owner uuid, p_t0 timestamptz, p_t1 timestamptz, p_dim text)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    WITH rows AS (
        SELECT coalesce(nullif(btrim(CASE WHEN p_dim = 'niche' THEN s.niche ELSE s.city END), ''),
                        'Unknown') AS name,
               l.status, l.deal_value,
               (l.closed_at >= p_t0 AND l.closed_at < p_t1) AS closed_in_range
        FROM crm_leads l
        JOIN cleaned_shops s ON s.place_id = l.place_id
        WHERE (p_owner IS NULL OR l.assigned_to = p_owner)
          AND (l.status NOT IN ('won', 'lost') OR (l.closed_at >= p_t0 AND l.closed_at < p_t1))
    ), g AS (
        SELECT min(name) AS name,
               count(*) AS leads,
               count(*) FILTER (WHERE status = 'won' AND closed_in_range) AS won,
               count(*) FILTER (WHERE status = 'lost' AND closed_in_range) AS lost,
               coalesce(sum(deal_value) FILTER (WHERE status = 'won' AND closed_in_range), 0) AS revenue
        FROM rows
        GROUP BY lower(name)
    ), ranked AS (
        SELECT g.*, row_number() OVER (ORDER BY revenue DESC, won DESC, leads DESC, name) AS rn
        FROM g
    ), folded AS (
        SELECT CASE WHEN rn <= 10 THEN name ELSE 'Other' END AS name,
               (rn > 10) AS other,
               sum(leads) AS leads, sum(won) AS won, sum(lost) AS lost, sum(revenue) AS revenue,
               min(rn) AS rn
        FROM ranked
        GROUP BY 1, 2
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object(
               'name', name, 'other', other, 'leads', leads, 'won', won, 'lost', lost,
               'revenue', revenue,
               'win_rate', CASE WHEN won + lost > 0 THEN round(won::numeric / (won + lost), 4) END
           ) ORDER BY other, rn), '[]'::jsonb)
    FROM folded
$$;

-- ---------------------------------------------------------------------------
-- 4. sales_stats — everything on the Analytics page, in one call
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION sales_stats(p_from date, p_to date, p_owner uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_owner uuid;
    v_days integer;
    v_t0 timestamptz;
    v_t1 timestamptz;
    v_p0 timestamptz;
    v_unit text;
    v_trend jsonb;
    v_funnel jsonb;
    v_pipeline jsonb;
    v_bands jsonb;
    v_lost jsonb;
    v_effort jsonb;
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to see these numbers.' USING ERRCODE = '42501';
    END IF;
    IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
        RAISE EXCEPTION 'Pick a start date on or before the end date.' USING ERRCODE = '22023';
    END IF;
    v_days := p_to - p_from + 1;
    IF v_days > 400 THEN
        RAISE EXCEPTION 'Pick a range of 400 days or less.' USING ERRCODE = '22023';
    END IF;

    -- Reps always see their own numbers, whatever they pass.
    v_owner := CASE WHEN is_admin() THEN p_owner ELSE auth.uid() END;
    v_t0 := p_from::timestamp AT TIME ZONE 'Asia/Kolkata';
    v_t1 := (p_to + 1)::timestamp AT TIME ZONE 'Asia/Kolkata';
    v_p0 := (p_from - v_days)::timestamp AT TIME ZONE 'Asia/Kolkata';
    v_unit := CASE WHEN v_days <= 31 THEN 'day' ELSE 'week' END;

    -- Trend: every day (or Monday-start week), zeros included.
    WITH b AS (
        SELECT gs::date AS d
        FROM generate_series(
            CASE WHEN v_unit = 'week' THEN date_trunc('week', p_from::timestamp)::date ELSE p_from END,
            p_to,
            CASE WHEN v_unit = 'week' THEN interval '7 days' ELSE interval '1 day' END) gs
    ), w AS (
        SELECT _ist_bucket(l.closed_at, v_unit) AS d,
               count(*) AS won,
               coalesce(sum(l.deal_value), 0) AS revenue
        FROM crm_leads l
        WHERE l.status = 'won' AND l.closed_at >= v_t0 AND l.closed_at < v_t1
          AND (v_owner IS NULL OR l.assigned_to = v_owner)
        GROUP BY 1
    ), e AS (
        SELECT _ist_bucket(a.created_at, v_unit) AS d,
               count(*) FILTER (WHERE a.type = 'call') AS calls,
               count(*) FILTER (WHERE a.type = 'whatsapp') AS whatsapp,
               count(*) FILTER (WHERE a.type = 'visit') AS visits
        FROM lead_activity a
        WHERE a.type IN ('call', 'whatsapp', 'visit')
          AND a.created_at >= v_t0 AND a.created_at < v_t1
          AND (v_owner IS NULL OR a.created_by = v_owner)
        GROUP BY 1
    )
    SELECT jsonb_agg(jsonb_build_object(
               'start', b.d,
               'won', coalesce(w.won, 0), 'revenue', coalesce(w.revenue, 0),
               'calls', coalesce(e.calls, 0), 'whatsapp', coalesce(e.whatsapp, 0),
               'visits', coalesce(e.visits, 0)
           ) ORDER BY b.d)
    INTO v_trend
    FROM b
    LEFT JOIN w ON w.d = b.d
    LEFT JOIN e ON e.d = b.d;

    -- Funnel: of the leads that came in during the range (created, or assigned
    -- to this person), how many reached each stage. "Reached" = the furthest
    -- stage in their history or now; Lost isn't a stage; any contact attempt
    -- counts as Contacted.
    WITH cohort AS (
        SELECT l.id, l.status
        FROM crm_leads l
        WHERE CASE WHEN v_owner IS NULL
                   THEN l.created_at >= v_t0 AND l.created_at < v_t1
                   ELSE l.assigned_to = v_owner AND l.assigned_at >= v_t0 AND l.assigned_at < v_t1
              END
    ), reach AS (
        SELECT c.id,
               coalesce((
                   SELECT max(s)
                   FROM (
                       SELECT c.status AS s WHERE c.status <> 'lost'
                       UNION ALL
                       SELECT (v.val)::lead_status
                       FROM lead_activity a
                       CROSS JOIN LATERAL (VALUES (a.meta->>'from'), (a.meta->>'to')) v(val)
                       WHERE a.lead_id = c.id AND a.type = 'status_change'
                         AND v.val = ANY (enum_range(NULL::lead_status)::text[])
                         AND v.val <> 'lost'
                       UNION ALL
                       SELECT 'contacted'::lead_status
                       WHERE EXISTS (SELECT 1 FROM lead_activity a
                                     WHERE a.lead_id = c.id
                                       AND a.type IN ('call', 'whatsapp', 'visit', 'checkin'))
                   ) u
               ), 'new'::lead_status) AS reached
        FROM cohort c
    )
    SELECT jsonb_agg(jsonb_build_object(
               'stage', st,
               'n', (SELECT count(*) FROM reach r WHERE r.reached >= st)
           ) ORDER BY st)
    INTO v_funnel
    FROM unnest(enum_range('new'::lead_status, 'won'::lead_status)) st;

    -- Open pipeline right now, by stage.
    SELECT jsonb_agg(jsonb_build_object('stage', st, 'n', coalesce(n.n, 0)) ORDER BY st)
    INTO v_pipeline
    FROM unnest(enum_range('new'::lead_status, 'negotiating'::lead_status)) st
    LEFT JOIN (
        SELECT l.status, count(*) AS n
        FROM crm_leads l
        WHERE l.status NOT IN ('won', 'lost')
          AND (v_owner IS NULL OR l.assigned_to = v_owner)
        GROUP BY l.status
    ) n ON n.status = st;

    -- Win rate by heat score, for leads closed in the range.
    SELECT jsonb_agg(jsonb_build_object(
               'band', b.band,
               'won', coalesce(x.won, 0), 'lost', coalesce(x.lost, 0),
               'win_rate', CASE WHEN coalesce(x.won, 0) + coalesce(x.lost, 0) > 0
                                THEN round(x.won::numeric / (x.won + x.lost), 4) END
           ) ORDER BY b.ord)
    INTO v_bands
    FROM (VALUES ('hot', 1), ('warm', 2), ('cold', 3)) b(band, ord)
    LEFT JOIN (
        SELECT CASE WHEN l.heat_score >= 70 THEN 'hot'
                    WHEN l.heat_score >= 40 THEN 'warm'
                    ELSE 'cold' END AS band,
               count(*) FILTER (WHERE l.status = 'won') AS won,
               count(*) FILTER (WHERE l.status = 'lost') AS lost
        FROM crm_leads l
        WHERE l.closed_at >= v_t0 AND l.closed_at < v_t1
          AND l.status IN ('won', 'lost')
          AND (v_owner IS NULL OR l.assigned_to = v_owner)
        GROUP BY 1
    ) x ON x.band = b.band;

    -- Why we lose.
    SELECT coalesce(jsonb_agg(jsonb_build_object('reason', reason, 'n', n) ORDER BY n DESC, reason),
                    '[]'::jsonb)
    INTO v_lost
    FROM (
        SELECT coalesce(l.lost_reason, 'other') AS reason, count(*) AS n
        FROM crm_leads l
        WHERE l.status = 'lost' AND l.closed_at >= v_t0 AND l.closed_at < v_t1
          AND (v_owner IS NULL OR l.assigned_to = v_owner)
        GROUP BY 1
    ) r;

    -- Effort by channel.
    SELECT jsonb_build_object(
               'calls', count(*) FILTER (WHERE a.type = 'call'),
               'calls_positive', count(*) FILTER (WHERE a.type = 'call' AND _is_positive_outcome(a.meta)),
               'whatsapp', count(*) FILTER (WHERE a.type = 'whatsapp'),
               'whatsapp_positive', count(*) FILTER (WHERE a.type = 'whatsapp' AND _is_positive_outcome(a.meta)),
               'visits', count(*) FILTER (WHERE a.type = 'visit'),
               'visits_positive', count(*) FILTER (WHERE a.type = 'visit' AND _is_positive_outcome(a.meta)),
               'checkins', count(*) FILTER (WHERE a.type = 'checkin'),
               'checkins_verified', count(*) FILTER (WHERE a.type = 'checkin'
                                                     AND (a.meta->>'verified')::boolean IS TRUE)
           )
    INTO v_effort
    FROM lead_activity a
    WHERE a.type IN ('call', 'whatsapp', 'visit', 'checkin')
      AND a.created_at >= v_t0 AND a.created_at < v_t1
      AND (v_owner IS NULL OR a.created_by = v_owner);

    RETURN jsonb_build_object(
        'from', p_from,
        'to', p_to,
        'owner', v_owner,
        'unit', v_unit,
        'kpis', jsonb_build_object(
            'current', _sales_kpis(v_owner, v_t0, v_t1),
            'previous', _sales_kpis(v_owner, v_p0, v_t0)
        ),
        'trend', coalesce(v_trend, '[]'::jsonb),
        'funnel', v_funnel,
        'pipeline', v_pipeline,
        'bands', v_bands,
        'cities', _sales_breakdown(v_owner, v_t0, v_t1, 'city'),
        'niches', _sales_breakdown(v_owner, v_t0, v_t1, 'niche'),
        'lost_reasons', v_lost,
        'effort', v_effort
    );
END;
$$;

-- ---------------------------------------------------------------------------
-- 5. team_leaderboard — one row per active teammate (names only, no emails)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION team_leaderboard(p_from date, p_to date)
RETURNS TABLE (
    id uuid, name text, role text,
    won bigint, revenue numeric, win_rate numeric,
    calls bigint, whatsapp bigint, visits bigint, checkins_verified bigint, positive bigint,
    open_leads bigint, overdue bigint
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
#variable_conflict use_column
DECLARE
    v_t0 timestamptz;
    v_t1 timestamptz;
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to see the leaderboard.' USING ERRCODE = '42501';
    END IF;
    IF NOT is_admin() AND NOT coalesce((SELECT t.leaderboard_visible FROM team_settings t), false) THEN
        RAISE EXCEPTION 'Your admin hasn''t shared the leaderboard.' USING ERRCODE = '42501';
    END IF;
    IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
        RAISE EXCEPTION 'Pick a start date on or before the end date.' USING ERRCODE = '22023';
    END IF;
    IF p_to - p_from + 1 > 400 THEN
        RAISE EXCEPTION 'Pick a range of 400 days or less.' USING ERRCODE = '22023';
    END IF;
    v_t0 := p_from::timestamp AT TIME ZONE 'Asia/Kolkata';
    v_t1 := (p_to + 1)::timestamp AT TIME ZONE 'Asia/Kolkata';

    RETURN QUERY
    SELECT p.id,
           coalesce(nullif(btrim(p.full_name), ''), 'Teammate'),
           p.role,
           coalesce(c.won, 0), coalesce(c.revenue, 0),
           CASE WHEN coalesce(c.won, 0) + coalesce(c.lost, 0) > 0
                THEN round(c.won::numeric / (c.won + c.lost), 4) END,
           coalesce(a.calls, 0), coalesce(a.whatsapp, 0), coalesce(a.visits, 0),
           coalesce(a.checkins_verified, 0), coalesce(a.positive, 0),
           coalesce(o.open_leads, 0), coalesce(o.overdue, 0)
    FROM profiles p
    LEFT JOIN LATERAL (
        SELECT count(*) FILTER (WHERE l.status = 'won') AS won,
               count(*) FILTER (WHERE l.status = 'lost') AS lost,
               coalesce(sum(l.deal_value) FILTER (WHERE l.status = 'won'), 0) AS revenue
        FROM crm_leads l
        WHERE l.assigned_to = p.id AND l.closed_at >= v_t0 AND l.closed_at < v_t1
    ) c ON true
    LEFT JOIN LATERAL (
        SELECT count(*) FILTER (WHERE x.type = 'call') AS calls,
               count(*) FILTER (WHERE x.type = 'whatsapp') AS whatsapp,
               count(*) FILTER (WHERE x.type = 'visit') AS visits,
               count(*) FILTER (WHERE x.type = 'checkin' AND (x.meta->>'verified')::boolean IS TRUE)
                   AS checkins_verified,
               count(*) FILTER (WHERE x.type IN ('call', 'whatsapp', 'visit')
                                  AND _is_positive_outcome(x.meta)) AS positive
        FROM lead_activity x
        WHERE x.created_by = p.id AND x.created_at >= v_t0 AND x.created_at < v_t1
          AND x.type IN ('call', 'whatsapp', 'visit', 'checkin')
    ) a ON true
    LEFT JOIN LATERAL (
        SELECT count(*) AS open_leads,
               count(*) FILTER (WHERE l.next_follow_up_at < now()) AS overdue
        FROM crm_leads l
        WHERE l.assigned_to = p.id AND l.status NOT IN ('won', 'lost')
    ) o ON true
    WHERE p.active
    ORDER BY coalesce(c.revenue, 0) DESC, coalesce(c.won, 0) DESC,
             coalesce(a.calls, 0) + coalesce(a.whatsapp, 0) + coalesce(a.visits, 0) DESC,
             lower(coalesce(p.full_name, ''));
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. set_leaderboard_visible — admins choose whether reps see the leaderboard
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION set_leaderboard_visible(p_visible boolean)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can change this.' USING ERRCODE = '42501';
    END IF;
    IF p_visible IS NULL THEN
        RAISE EXCEPTION 'Choose on or off.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO team_settings (id, leaderboard_visible, updated_at, updated_by)
    VALUES (true, p_visible, now(), auth.uid())
    ON CONFLICT (id) DO UPDATE
        SET leaderboard_visible = EXCLUDED.leaderboard_visible,
            updated_at = EXCLUDED.updated_at,
            updated_by = EXCLUDED.updated_by;
    RETURN p_visible;
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION _is_positive_outcome(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _ist_bucket(timestamptz, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _sales_kpis(uuid, timestamptz, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION _sales_breakdown(uuid, timestamptz, timestamptz, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION sales_stats(date, date, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION team_leaderboard(date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION set_leaderboard_visible(boolean) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION _is_positive_outcome(jsonb) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION _ist_bucket(timestamptz, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION _sales_kpis(uuid, timestamptz, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION _sales_breakdown(uuid, timestamptz, timestamptz, text) TO service_role;
GRANT EXECUTE ON FUNCTION sales_stats(date, date, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION team_leaderboard(date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION set_leaderboard_visible(boolean) TO authenticated;
