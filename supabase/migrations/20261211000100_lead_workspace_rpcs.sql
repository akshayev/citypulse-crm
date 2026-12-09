-- Phase 3: lead workspace + outreach (part 2 of 2: RPCs).
--
-- search_leads / lead_counts: server-side search, filters, sort and paging over
--   every lead the caller may see (SECURITY INVOKER, so RLS still decides).
-- log_lead_outcome: one call / WhatsApp / visit result, the stage change and the
--   next follow-up, in one transaction.
-- save_lead_pitch: stores the generated pitch and logs it.

-- ---------------------------------------------------------------------------
-- Shared filter. p (jsonb):
--   q         text      name / city contains; a digits-only q (4+) also matches phones
--   statuses  text[]    stages to include (ignored when p_use_status = false)
--   heat_min  int
--   tags      text[]    any of
--   city      text      exact (case-insensitive)
--   niche     text      exact (case-insensitive)
--   due       text      overdue | today | week | none
--   owner     text      me | unassigned | any
-- Times use India Standard Time for "today".
-- ---------------------------------------------------------------------------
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
           OR (fq.owner = 'unassigned' AND l.assigned_to IS NULL))
      AND (fq.due IS NULL
           OR (fq.due = 'overdue' AND l.next_follow_up_at < now())
           OR (fq.due = 'today' AND l.next_follow_up_at < fq.end_of_today)
           OR (fq.due = 'week' AND l.next_follow_up_at < fq.end_of_today + interval '6 days')
           OR (fq.due = 'none' AND l.next_follow_up_at IS NULL
               AND l.status NOT IN ('won', 'lost')))
$$;

-- ---------------------------------------------------------------------------
-- search_leads(p) — p also takes sort (newest | oldest | hottest | follow_up |
-- last_contacted), limit (1–200, default 50) and offset.
-- Each row: lead (jsonb, with a nested "cleaned_shops" object and "owner":
-- you | teammate | unassigned) and total_count for the whole filtered set.
-- ---------------------------------------------------------------------------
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
        SELECT l.*, count(*) OVER () AS total
        FROM _filtered_leads(p, true) l
    )
    SELECT
        to_jsonb(r) - 'total' - 'column_order'
            || jsonb_build_object(
                'owner', CASE WHEN r.assigned_to IS NULL THEN 'unassigned'
                              WHEN r.assigned_to = auth.uid() THEN 'you'
                              ELSE 'teammate' END,
                'cleaned_shops', jsonb_build_object(
                    'shop_name', s.shop_name, 'phone', s.phone, 'website', s.website,
                    'address', s.address, 'city', s.city, 'niche', s.niche,
                    'rating', s.rating, 'review_count', s.review_count,
                    'thumbnail_url', s.thumbnail_url, 'serpapi_thumbnail', s.serpapi_thumbnail,
                    'data_cid', s.data_cid, 'lat_lng', s.lat_lng::text
                )
            ) AS lead,
        r.total AS total_count
    FROM rows r
    JOIN cleaned_shops s ON s.place_id = r.place_id
    CROSS JOIN opts o
    ORDER BY
        CASE WHEN o.sort = 'hottest' THEN r.heat_score END DESC NULLS LAST,
        CASE WHEN o.sort = 'follow_up' THEN r.next_follow_up_at END ASC NULLS LAST,
        CASE WHEN o.sort = 'last_contacted' THEN r.last_contacted_at END DESC NULLS LAST,
        CASE WHEN o.sort = 'oldest' THEN r.created_at END ASC,
        r.created_at DESC,
        r.id
    LIMIT (SELECT lim FROM opts) OFFSET (SELECT off FROM opts)
$$;

-- ---------------------------------------------------------------------------
-- lead_counts(p) — leads per stage for the same filters (stages ignored), plus
-- the average heat per stage. Drives stage tabs, board headers and Analytics.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION lead_counts(p jsonb DEFAULT '{}'::jsonb)
RETURNS TABLE (status lead_status, n bigint, avg_heat numeric)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    SELECT l.status, count(*), round(avg(l.heat_score), 1)
    FROM _filtered_leads(p, false) l
    GROUP BY l.status
$$;

-- ---------------------------------------------------------------------------
-- Same visibility rule as the crm_leads RLS policies.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION _can_work_lead(p_assigned_to uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT auth.uid() IS NOT NULL
       AND (is_admin() OR p_assigned_to IS NULL OR p_assigned_to = auth.uid())
$$;

-- ---------------------------------------------------------------------------
-- log_lead_outcome — record one contact attempt and move the lead on.
--   p_channel   call | whatsapp | visit
--   p_outcome   see the lists below (mirrored in frontend lib/leads/outcomes.ts)
--   p_status    new stage, or NULL to keep it (a lead still on New becomes Contacted)
--   p_next_follow_up  required, in the future, within a year — unless Won / Lost
--   p_lost_reason     required for Lost
-- Returns the updated lead row as jsonb.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION log_lead_outcome(
    p_lead uuid,
    p_channel text,
    p_outcome text,
    p_note text DEFAULT NULL,
    p_next_follow_up timestamptz DEFAULT NULL,
    p_status lead_status DEFAULT NULL,
    p_lost_reason text DEFAULT NULL,
    p_lost_note text DEFAULT NULL,
    p_deal_value numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_lead crm_leads%ROWTYPE;
    v_status lead_status;
    v_closed boolean;
    v_note text := nullif(btrim(coalesce(p_note, '')), '');
    v_outcomes text[];
BEGIN
    SELECT * INTO v_lead FROM crm_leads WHERE id = p_lead FOR UPDATE;
    IF NOT FOUND OR NOT _can_work_lead(v_lead.assigned_to) THEN
        RAISE EXCEPTION 'Lead not found or not yours to update.' USING ERRCODE = '42501';
    END IF;

    v_outcomes := CASE p_channel
        WHEN 'call' THEN ARRAY['no_answer', 'busy', 'wrong_number', 'not_interested',
                               'interested', 'meeting_booked']
        WHEN 'whatsapp' THEN ARRAY['sent', 'replied_interested', 'replied_not_interested',
                                   'no_reply']
        WHEN 'visit' THEN ARRAY['met_interested', 'met_not_interested', 'owner_unavailable',
                                'shop_closed']
    END;
    IF v_outcomes IS NULL THEN
        RAISE EXCEPTION 'Unknown channel "%".', p_channel USING ERRCODE = '22023';
    END IF;
    IF NOT (p_outcome = ANY (v_outcomes)) THEN
        RAISE EXCEPTION 'Unknown outcome "%" for %.', p_outcome, p_channel USING ERRCODE = '22023';
    END IF;
    IF v_note IS NOT NULL AND char_length(v_note) > 2000 THEN
        RAISE EXCEPTION 'Note is too long (2000 characters max).' USING ERRCODE = '22023';
    END IF;

    v_status := coalesce(p_status, v_lead.status);
    IF v_status = 'new' THEN
        v_status := 'contacted';   -- any logged contact means it was contacted
    END IF;
    v_closed := v_status IN ('won', 'lost');

    IF NOT v_closed THEN
        IF p_next_follow_up IS NULL THEN
            RAISE EXCEPTION 'Set the next follow-up date.' USING ERRCODE = '22023';
        END IF;
        IF p_next_follow_up <= now() OR p_next_follow_up > now() + interval '366 days' THEN
            RAISE EXCEPTION 'The follow-up must be in the future (within a year).'
                USING ERRCODE = '22023';
        END IF;
    END IF;
    IF v_status = 'lost' AND p_lost_reason IS NULL THEN
        RAISE EXCEPTION 'Choose why the lead was lost.' USING ERRCODE = '22023';
    END IF;
    IF p_deal_value IS NOT NULL AND p_deal_value < 0 THEN
        RAISE EXCEPTION 'Deal value can''t be negative.' USING ERRCODE = '22023';
    END IF;

    INSERT INTO lead_activity (lead_id, type, content, meta, created_by)
    VALUES (
        p_lead, p_channel, v_note,
        jsonb_build_object(
            'outcome', p_outcome,
            'next_follow_up_at', CASE WHEN v_closed THEN NULL ELSE p_next_follow_up END,
            'status_from', v_lead.status,
            'status_to', v_status
        ),
        auth.uid()
    );

    UPDATE crm_leads SET
        status = v_status,
        assigned_to = coalesce(assigned_to, auth.uid()),
        last_contacted_at = now(),
        last_outcome = p_channel || ':' || p_outcome,
        next_follow_up_at = CASE WHEN v_closed THEN NULL ELSE p_next_follow_up END,
        lost_reason = CASE WHEN v_status = 'lost' THEN p_lost_reason ELSE NULL END,
        lost_note = CASE WHEN v_status = 'lost'
                         THEN nullif(btrim(coalesce(p_lost_note, '')), '') ELSE NULL END,
        deal_value = CASE WHEN v_status = 'won' THEN coalesce(p_deal_value, deal_value)
                          ELSE deal_value END
    WHERE id = p_lead
    RETURNING * INTO v_lead;

    RETURN to_jsonb(v_lead);
END;
$$;

-- ---------------------------------------------------------------------------
-- save_lead_pitch — store the generated (and possibly edited) message.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION save_lead_pitch(p_lead uuid, p_text text, p_language text DEFAULT 'en')
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_assigned uuid;
    v_text text := nullif(btrim(coalesce(p_text, '')), '');
BEGIN
    SELECT assigned_to INTO v_assigned FROM crm_leads WHERE id = p_lead FOR UPDATE;
    IF NOT FOUND OR NOT _can_work_lead(v_assigned) THEN
        RAISE EXCEPTION 'Lead not found or not yours to update.' USING ERRCODE = '42501';
    END IF;
    IF v_text IS NULL OR char_length(v_text) > 2000 THEN
        RAISE EXCEPTION 'The message must be 1–2000 characters.' USING ERRCODE = '22023';
    END IF;
    IF p_language NOT IN ('en', 'ml', 'hi') THEN
        RAISE EXCEPTION 'Unknown language "%".', p_language USING ERRCODE = '22023';
    END IF;

    UPDATE crm_leads
    SET pitch_script = v_text,
        assigned_to = coalesce(assigned_to, auth.uid())
    WHERE id = p_lead;

    INSERT INTO lead_activity (lead_id, type, content, meta, created_by)
    VALUES (p_lead, 'pitch', v_text, jsonb_build_object('language', p_language), auth.uid());
END;
$$;

-- ---------------------------------------------------------------------------
-- Grants: signed-in users only.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION _filtered_leads(jsonb, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION search_leads(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION lead_counts(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _can_work_lead(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION log_lead_outcome(uuid, text, text, text, timestamptz, lead_status, text, text, numeric)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION save_lead_pitch(uuid, text, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION _filtered_leads(jsonb, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION search_leads(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION lead_counts(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION _can_work_lead(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION log_lead_outcome(uuid, text, text, text, timestamptz, lead_status, text, text, numeric)
    TO authenticated;
GRANT EXECUTE ON FUNCTION save_lead_pitch(uuid, text, text) TO authenticated;
