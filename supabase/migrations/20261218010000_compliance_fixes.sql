-- Phase 9 review fixes.

-- 1. Map pins carry the Do-Not-Contact flag and attempt count, like lead cards.
--    The return type changes, so the function is dropped and made again.
DROP FUNCTION IF EXISTS map_leads(jsonb, boolean, integer);
CREATE FUNCTION map_leads(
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
    in_plan_today boolean,
    dnc boolean,
    recent_attempts integer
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
                WHERE v.user_id = auth.uid() AND v.plan_date = _ist_today() AND v.lead_id = l.id),
        _place_dnc(l.place_id),
        _recent_attempts(l.id)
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
REVOKE ALL ON FUNCTION map_leads(jsonb, boolean, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION map_leads(jsonb, boolean, integer) TO authenticated;

-- 2. A website typed with a query or fragment must still match its domain.
CREATE OR REPLACE FUNCTION _norm_domain(p text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
    SELECT CASE WHEN d = '' OR d = ANY (_generic_hosts()) THEN NULL ELSE d END
    FROM (SELECT lower(btrim(split_part(split_part(split_part(regexp_replace(regexp_replace(coalesce(p, ''),
              '^\s*https?://', '', 'i'), '^www\.', '', 'i'), '/', 1), '?', 1), '#', 1))) AS d) x
$$;

-- 3. Refusals recorded before the Do-Not-Contact trigger existed.
SELECT _dnc_from_place(l.place_id, l.id, 'Asked not to be contacted')
FROM crm_leads l WHERE l.lost_reason = 'do_not_contact';
UPDATE crm_leads SET next_follow_up_at = NULL
WHERE lost_reason = 'do_not_contact' AND next_follow_up_at IS NOT NULL;

-- 4. Keep who did it after their account is deleted. A foreign key that nulls
--    the column is an UPDATE, which the append-only log refuses, so the delete
--    failed. The id is only ever written from an existing profile.
ALTER TABLE audit_log DROP CONSTRAINT IF EXISTS audit_log_actor_fkey;

-- 5. Deleting a profile must be able to clear cleaned_shops.first_seen_by.
CREATE OR REPLACE FUNCTION _cleaned_shops_keep_first_seen()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    NEW.source := coalesce(OLD.source, NEW.source);
    NEW.first_seen_at := coalesce(OLD.first_seen_at, NEW.first_seen_at);
    IF NEW.first_seen_by IS NOT NULL OR EXISTS (SELECT 1 FROM profiles p WHERE p.id = OLD.first_seen_by) THEN
        NEW.first_seen_by := coalesce(OLD.first_seen_by, NEW.first_seen_by);
    END IF;
    NEW.first_seen_run_id := coalesce(OLD.first_seen_run_id, NEW.first_seen_run_id);
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION _cleaned_shops_keep_first_seen() FROM PUBLIC, anon, authenticated;

-- 6. A reopened lead can be blanked again if it is lost again.
CREATE OR REPLACE FUNCTION _crm_leads_reopened()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF OLD.status = 'lost' AND NEW.status <> 'lost' THEN
        NEW.anonymised_at := NULL;
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION _crm_leads_reopened() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS trg_crm_leads_reopened ON crm_leads;
CREATE TRIGGER trg_crm_leads_reopened BEFORE UPDATE OF status ON crm_leads
    FOR EACH ROW EXECUTE FUNCTION _crm_leads_reopened();
UPDATE crm_leads SET anonymised_at = NULL WHERE status <> 'lost' AND anonymised_at IS NOT NULL;

-- 7. Searching the list for "+91 98765 43210" finds the stored 9876543210.
CREATE OR REPLACE FUNCTION dnc_list(p_search text DEFAULT NULL, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
RETURNS TABLE (id uuid, phone text, website_domain text, place_id text, shop_name text, reason text,
               blocked_at timestamptz, blocked_by_name text, total bigint)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    WITH q AS (
        SELECT nullif(btrim(coalesce(p_search, '')), '') AS text,
               -- digits, only when the search looks like a phone number
               CASE WHEN p_search ~ '^[0-9[:space:]+().-]+$'
                     AND length(regexp_replace(p_search, '[^0-9]', '', 'g')) >= 4
                    THEN regexp_replace(p_search, '[^0-9]', '', 'g') END AS digits
    )
    SELECT d.id, d.phone::text, d.website_domain::text, d.place_id::text, d.shop_name, d.reason, d.blocked_at,
           (SELECT coalesce(nullif(p.full_name, ''), 'A teammate') FROM profiles p WHERE p.id = d.blocked_by),
           count(*) OVER ()
    FROM dnc_registry d CROSS JOIN q
    WHERE is_member()
      AND (q.text IS NULL
           OR d.phone ILIKE '%' || q.text || '%'
           OR d.website_domain ILIKE '%' || q.text || '%'
           OR d.shop_name ILIKE '%' || q.text || '%'
           OR (q.digits IS NOT NULL AND (d.phone LIKE '%' || q.digits || '%' OR d.phone = _norm_phone(q.text))))
    ORDER BY d.blocked_at DESC, d.id
    LIMIT least(greatest(coalesce(p_limit, 50), 1), 200) OFFSET greatest(coalesce(p_offset, 0), 0)
$$;
