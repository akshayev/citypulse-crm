-- Phase 4: Today queue + reminders.
--
-- _lead_card:          one lead as the JSON the UI uses (shared by search_leads / today_queue).
-- today_queue:         the caller's work for today, in buckets.
-- snooze_lead:         move the next follow-up without logging a contact.
-- push_subscriptions:  devices that receive reminders (web push).
-- claim_due_reminders / claim_daily_digests: used by the backend sender only.

-- ---------------------------------------------------------------------------
-- New columns, tables and activity type
-- ---------------------------------------------------------------------------
ALTER TABLE crm_leads ADD COLUMN IF NOT EXISTS reminded_at timestamptz;

ALTER TABLE lead_activity DROP CONSTRAINT IF EXISTS lead_activity_type_check;
ALTER TABLE lead_activity ADD CONSTRAINT lead_activity_type_check CHECK (
    type IN ('note', 'status_change', 'pitch', 'assignment', 'call', 'whatsapp', 'visit', 'snooze')
);

CREATE TABLE IF NOT EXISTS push_subscriptions (
    id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    endpoint        text NOT NULL UNIQUE CHECK (char_length(endpoint) <= 1000),
    p256dh          text NOT NULL CHECK (char_length(p256dh) <= 200),
    auth            text NOT NULL CHECK (char_length(auth) <= 100),
    user_agent      text CHECK (char_length(user_agent) <= 300),
    created_at      timestamptz NOT NULL DEFAULT now(),
    last_success_at timestamptz,
    failures        int NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_push_subscriptions_user ON push_subscriptions (user_id);

ALTER TABLE push_subscriptions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "own_select_push_subscriptions" ON push_subscriptions;
CREATE POLICY "own_select_push_subscriptions" ON push_subscriptions
    FOR SELECT TO authenticated USING (user_id = auth.uid());
DROP POLICY IF EXISTS "own_delete_push_subscriptions" ON push_subscriptions;
CREATE POLICY "own_delete_push_subscriptions" ON push_subscriptions
    FOR DELETE TO authenticated USING (user_id = auth.uid());
-- Inserts and updates go through save_push_subscription only.

-- One row per user, day and kind of scheduled message (e.g. the morning digest).
CREATE TABLE IF NOT EXISTS reminder_log (
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    day     date NOT NULL,
    kind    text NOT NULL,
    sent_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, day, kind)
);
ALTER TABLE reminder_log ENABLE ROW LEVEL SECURITY;   -- no policies: backend only

CREATE INDEX IF NOT EXISTS idx_crm_leads_owner_follow_up
    ON crm_leads (assigned_to, next_follow_up_at)
    WHERE status NOT IN ('won', 'lost');

-- ---------------------------------------------------------------------------
-- _lead_card(l) — the lead as the UI sees it: row fields, nested shop, owner.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION _lead_card(l crm_leads)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    SELECT to_jsonb(l) - 'column_order' - 'reminded_at'
        || jsonb_build_object(
            'owner', CASE WHEN l.assigned_to IS NULL THEN 'unassigned'
                          WHEN l.assigned_to = auth.uid() THEN 'you'
                          ELSE 'teammate' END,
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

-- search_leads: same output as Phase 3, now built with _lead_card.
CREATE OR REPLACE FUNCTION search_leads(p jsonb DEFAULT '{}'::jsonb)
RETURNS TABLE (lead jsonb, total_count bigint)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    WITH opts AS (
        SELECT coalesce(nullif(p->>'sort', ''), 'newest') AS sort,
               least(greatest(coalesce(nullif(p->>'limit', '')::int, 50), 1), 200) AS lim,
               greatest(coalesce(nullif(p->>'offset', '')::int, 0), 0) AS off
    ), rows AS (
        SELECT l AS r, count(*) OVER () AS total
        FROM _filtered_leads(p, true) l
    )
    SELECT _lead_card(x.r), x.total
    FROM rows x
    CROSS JOIN opts o
    ORDER BY
        CASE WHEN o.sort = 'hottest' THEN (x.r).heat_score END DESC NULLS LAST,
        CASE WHEN o.sort = 'follow_up' THEN (x.r).next_follow_up_at END ASC NULLS LAST,
        CASE WHEN o.sort = 'last_contacted' THEN (x.r).last_contacted_at END DESC NULLS LAST,
        CASE WHEN o.sort = 'oldest' THEN (x.r).created_at END ASC,
        (x.r).created_at DESC,
        (x.r).id
    LIMIT (SELECT lim FROM opts) OFFSET (SELECT off FROM opts)
$$;

-- ---------------------------------------------------------------------------
-- today_queue(p) — p.scope: mine (default) | team (admins only; others get mine).
-- Buckets, in order ("today" is India time):
--   overdue       open, follow-up before today                      oldest first
--   today         open, follow-up today                             by time
--   new_hot       new, heat >= 70, never contacted, no follow-up,
--                 mine or unassigned                                hottest, top 10
--   no_next_step  contacted..negotiating with no follow-up          least recently contacted, top 20
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION today_queue(p jsonb DEFAULT '{}'::jsonb)
RETURNS TABLE (bucket text, lead jsonb)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    WITH b AS (
        SELECT (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata') AS start_today,
               ((date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') + interval '1 day')
                   AT TIME ZONE 'Asia/Kolkata') AS end_today,
               (coalesce(p->>'scope', 'mine') = 'team' AND is_admin()) AS team
    ), q AS (
        SELECT 1 AS ord, 'overdue'::text AS bucket, l AS r,
               row_number() OVER (ORDER BY l.next_follow_up_at, l.id) AS rn
        FROM crm_leads l, b
        WHERE l.status NOT IN ('won', 'lost')
          AND l.next_follow_up_at < b.start_today
          AND (b.team OR l.assigned_to = auth.uid())
        UNION ALL
        SELECT 2, 'today', l,
               row_number() OVER (ORDER BY l.next_follow_up_at, l.id)
        FROM crm_leads l, b
        WHERE l.status NOT IN ('won', 'lost')
          AND l.next_follow_up_at >= b.start_today AND l.next_follow_up_at < b.end_today
          AND (b.team OR l.assigned_to = auth.uid())
        UNION ALL
        SELECT 3, 'new_hot', l,
               row_number() OVER (ORDER BY l.heat_score DESC, l.created_at DESC, l.id)
        FROM crm_leads l, b
        WHERE l.status = 'new' AND l.heat_score >= 70
          AND l.last_contacted_at IS NULL AND l.next_follow_up_at IS NULL
          AND (b.team OR l.assigned_to = auth.uid() OR l.assigned_to IS NULL)
        UNION ALL
        SELECT 4, 'no_next_step', l,
               row_number() OVER (ORDER BY l.last_contacted_at ASC NULLS FIRST, l.updated_at, l.id)
        FROM crm_leads l, b
        WHERE l.status IN ('contacted', 'interested', 'proposal', 'negotiating')
          AND l.next_follow_up_at IS NULL
          AND (b.team OR l.assigned_to = auth.uid())
    )
    SELECT q.bucket, _lead_card(q.r)
    FROM q
    WHERE q.rn <= CASE q.ord WHEN 3 THEN 10 WHEN 4 THEN 20 ELSE 200 END
    ORDER BY q.ord, q.rn
$$;

-- ---------------------------------------------------------------------------
-- snooze_lead — reschedule the next follow-up (no contact made). Claims an
-- unassigned lead, like every other action.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION snooze_lead(p_lead uuid, p_until timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_lead crm_leads%ROWTYPE;
BEGIN
    SELECT * INTO v_lead FROM crm_leads WHERE id = p_lead FOR UPDATE;
    IF NOT FOUND OR NOT _can_work_lead(v_lead.assigned_to) THEN
        RAISE EXCEPTION 'Lead not found or not yours to update.' USING ERRCODE = '42501';
    END IF;
    IF v_lead.status IN ('won', 'lost') THEN
        RAISE EXCEPTION 'This lead is closed. Reopen it to plan a follow-up.' USING ERRCODE = '22023';
    END IF;
    IF p_until IS NULL OR p_until <= now() OR p_until > now() + interval '366 days' THEN
        RAISE EXCEPTION 'The follow-up must be in the future (within a year).' USING ERRCODE = '22023';
    END IF;

    INSERT INTO lead_activity (lead_id, type, content, meta, created_by)
    VALUES (p_lead, 'snooze', NULL,
            jsonb_build_object('from', v_lead.next_follow_up_at, 'to', p_until), auth.uid());

    UPDATE crm_leads
    SET next_follow_up_at = p_until,
        assigned_to = coalesce(assigned_to, auth.uid())
    WHERE id = p_lead
    RETURNING * INTO v_lead;

    RETURN to_jsonb(v_lead) - 'reminded_at';
END;
$$;

-- ---------------------------------------------------------------------------
-- Push subscriptions: save (or move to the caller, for a shared device) / delete.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION save_push_subscription(
    p_endpoint text, p_p256dh text, p_auth text, p_user_agent text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Sign in first.' USING ERRCODE = '42501';
    END IF;
    IF p_endpoint IS NULL OR p_endpoint !~ '^https://' THEN
        RAISE EXCEPTION 'Invalid push endpoint.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO push_subscriptions (user_id, endpoint, p256dh, auth, user_agent)
    VALUES (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_user_agent, 300))
    ON CONFLICT (endpoint) DO UPDATE
    SET user_id = EXCLUDED.user_id,
        p256dh = EXCLUDED.p256dh,
        auth = EXCLUDED.auth,
        user_agent = EXCLUDED.user_agent,
        failures = 0;
END;
$$;

CREATE OR REPLACE FUNCTION delete_push_subscription(p_endpoint text)
RETURNS void
LANGUAGE sql
SECURITY INVOKER
SET search_path = public
AS $$
    DELETE FROM push_subscriptions WHERE endpoint = p_endpoint AND user_id = auth.uid();
$$;

-- ---------------------------------------------------------------------------
-- Backend sender only (service_role).
-- claim_due_reminders: follow-ups that came due in the last 12 hours and have
--   not been pushed yet. Marks them in the same statement, so a reminder goes
--   out once even with two senders. Snoozing to a later time re-arms it.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION claim_due_reminders(p_now timestamptz DEFAULT now())
RETURNS TABLE (user_id uuid, lead_id uuid, shop_name text, last_outcome text, next_follow_up_at timestamptz)
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = public
AS $$
    UPDATE crm_leads l
    SET reminded_at = p_now
    FROM cleaned_shops s
    WHERE s.place_id = l.place_id
      AND l.status NOT IN ('won', 'lost')
      AND l.assigned_to IS NOT NULL
      AND l.next_follow_up_at <= p_now
      AND l.next_follow_up_at > p_now - interval '12 hours'
      AND (l.reminded_at IS NULL OR l.reminded_at < l.next_follow_up_at)
    RETURNING l.assigned_to, l.id, s.shop_name::text, l.last_outcome, l.next_follow_up_at
$$;

-- claim_daily_digests: once a day, between 09:00 and 13:00 India time, each
-- user with a device and something due today gets one summary.
CREATE OR REPLACE FUNCTION claim_daily_digests(p_now timestamptz DEFAULT now())
RETURNS TABLE (user_id uuid, overdue bigint, today bigint)
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = public
AS $$
    WITH t AS (
        SELECT p_now AT TIME ZONE 'Asia/Kolkata' AS local_now
    ), b AS (
        SELECT (date_trunc('day', local_now) AT TIME ZONE 'Asia/Kolkata') AS start_today,
               ((date_trunc('day', local_now) + interval '1 day') AT TIME ZONE 'Asia/Kolkata') AS end_today,
               local_now::date AS day,
               extract(hour FROM local_now) BETWEEN 9 AND 12 AS ready
        FROM t
    ), counts AS (
        SELECT l.assigned_to AS user_id,
               count(*) FILTER (WHERE l.next_follow_up_at < b.start_today) AS overdue,
               count(*) FILTER (WHERE l.next_follow_up_at >= b.start_today) AS today
        FROM crm_leads l, b
        WHERE b.ready
          AND l.status NOT IN ('won', 'lost')
          AND l.assigned_to IS NOT NULL
          AND l.next_follow_up_at < b.end_today
          AND EXISTS (SELECT 1 FROM push_subscriptions ps WHERE ps.user_id = l.assigned_to)
        GROUP BY l.assigned_to
    ), ins AS (
        INSERT INTO reminder_log (user_id, day, kind)
        SELECT c.user_id, b.day, 'digest' FROM counts c, b
        ON CONFLICT DO NOTHING
        RETURNING reminder_log.user_id
    )
    SELECT c.user_id, c.overdue, c.today
    FROM counts c
    JOIN ins ON ins.user_id = c.user_id
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION _lead_card(crm_leads) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION search_leads(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION today_queue(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION snooze_lead(uuid, timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION save_push_subscription(text, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION delete_push_subscription(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION claim_due_reminders(timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION claim_daily_digests(timestamptz) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION _lead_card(crm_leads) TO authenticated;
GRANT EXECUTE ON FUNCTION search_leads(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION today_queue(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION snooze_lead(uuid, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION save_push_subscription(text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION delete_push_subscription(text) TO authenticated;
GRANT EXECUTE ON FUNCTION claim_due_reminders(timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION claim_daily_digests(timestamptz) TO service_role;

REVOKE ALL ON push_subscriptions FROM anon;
REVOKE ALL ON reminder_log FROM anon, authenticated;
GRANT SELECT, DELETE ON push_subscriptions TO authenticated;
GRANT ALL ON push_subscriptions, reminder_log TO service_role;
