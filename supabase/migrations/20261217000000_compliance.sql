-- Phase 9a: compliance.
--
--   * audit_log: append-only record of exports, Do-Not-Contact changes, team
--     changes, bulk assignment, settings, deletions and retention runs.
--   * "Asked not to be contacted" puts the business on Do-Not-Contact from any
--     path (outcome, stage change, bulk move, board Reject). DNC removals need
--     an admin and a reason.
--   * cleaned_shops keeps where and when a business was first found.
--   * Contact cap (a warning only): calls + WhatsApp per lead in a window.
--   * export_leads(): admins only, and logged in the same call.
--   * run_retention(): trims raw data and blanks leads lost over a year ago.
--   * forget_business(): erase request.

-- ---------------------------------------------------------------------------
-- 0. Small helpers
-- ---------------------------------------------------------------------------

-- Who is acting: the backend passes the admin as citypulse.actor; otherwise
-- the signed-in user; NULL means the system.
CREATE OR REPLACE FUNCTION _actor()
RETURNS uuid
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT coalesce(nullif(current_setting('citypulse.actor', true), '')::uuid, auth.uid())
$$;

-- Same rules as backend/scraper/normalize.py normalize_phone.
CREATE OR REPLACE FUNCTION _norm_phone(p text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    d text := regexp_replace(coalesce(p, ''), '\D', '', 'g');
BEGIN
    IF d = '' THEN RETURN NULL; END IF;
    IF length(d) = 11 AND left(d, 1) = '1' THEN d := substr(d, 2);
    ELSIF length(d) = 12 AND left(d, 2) = '91' THEN d := substr(d, 3);
    ELSIF length(d) = 11 AND left(d, 1) = '0' THEN d := substr(d, 2);
    END IF;
    RETURN CASE WHEN length(d) = 10 THEN d ELSE btrim(p) END;
END;
$$;

-- Website hosts many businesses share: never a Do-Not-Contact key.
CREATE OR REPLACE FUNCTION _generic_hosts()
RETURNS text[]
LANGUAGE sql
IMMUTABLE
AS $$
    SELECT ARRAY['instagram.com', 'facebook.com', 'm.facebook.com', 'fb.com', 'fb.me', 'wa.me', 'wa.link',
        'api.whatsapp.com', 'whatsapp.com', 'chat.whatsapp.com', 'linktr.ee', 'bit.ly', 'tinyurl.com', 'beacons.ai',
        'taplink.cc', 'linkin.bio', 'about.me', 'sites.google.com', 'google.com', 'g.page', 'goo.gl',
        'maps.app.goo.gl', 'maps.google.com', 'business.google.com', 'youtube.com', 'youtu.be', 'twitter.com',
        'x.com', 'linkedin.com', 'justdial.com', 'sulekha.com', 'zomato.com', 'swiggy.com', 'practo.com',
        'booksy.com', 'fresha.com', 'urbancompany.com', 'indiamart.com', 'tripadvisor.com', 'tripadvisor.in',
        'magicpin.in', 'nearbuy.com']
$$;

CREATE OR REPLACE FUNCTION _norm_domain(p text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
    SELECT CASE WHEN d = '' OR d = ANY (_generic_hosts()) THEN NULL ELSE d END
    FROM (SELECT lower(btrim(split_part(regexp_replace(regexp_replace(coalesce(p, ''),
              '^\s*https?://', '', 'i'), '^www\.', '', 'i'), '/', 1))) AS d) x
$$;

-- ---------------------------------------------------------------------------
-- 1. Audit log
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS audit_log (
    id        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    at        timestamptz NOT NULL DEFAULT now(),
    actor     uuid REFERENCES profiles(id) ON DELETE SET NULL,
    action    text NOT NULL,
    entity    text,
    entity_id text,
    details   jsonb NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS idx_audit_log_at ON audit_log (at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_log_action_at ON audit_log (action, at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_log_actor_at ON audit_log (actor, at DESC);

ALTER TABLE audit_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS audit_log_admin_read ON audit_log;
CREATE POLICY audit_log_admin_read ON audit_log FOR SELECT TO authenticated USING ((SELECT is_admin()));
-- Append-only: rows arrive only through _audit(); nobody can change or remove them.
REVOKE ALL ON audit_log FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON audit_log TO authenticated, service_role;

CREATE OR REPLACE FUNCTION _audit(p_action text, p_entity text, p_entity_id text, p_details jsonb DEFAULT '{}'::jsonb)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    INSERT INTO audit_log (actor, action, entity, entity_id, details)
    VALUES ((SELECT p.id FROM profiles p WHERE p.id = _actor()), p_action, p_entity, p_entity_id,
            coalesce(p_details, '{}'::jsonb))
$$;

-- Even the table owner's roles can't rewrite history by accident.
CREATE OR REPLACE FUNCTION _audit_log_immutable()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'The audit log can''t be changed.' USING ERRCODE = '42501';
END;
$$;
DROP TRIGGER IF EXISTS trg_audit_log_immutable ON audit_log;
CREATE TRIGGER trg_audit_log_immutable BEFORE UPDATE OR DELETE ON audit_log
    FOR EACH ROW EXECUTE FUNCTION _audit_log_immutable();

-- ---------------------------------------------------------------------------
-- 2. Do-Not-Contact
-- ---------------------------------------------------------------------------
ALTER TABLE dnc_registry ADD COLUMN IF NOT EXISTS source_lead_id uuid;

-- Put a lead's business on the list: phone, website domain and Google place id,
-- each its own row so the scraper's lookups each match. Returns rows added.
CREATE OR REPLACE FUNCTION _dnc_from_place(p_place text, p_lead uuid, p_reason text)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    s cleaned_shops%ROWTYPE;
    v_phone text;
    v_domain text;
    v_n integer := 0;
    v_k integer;
BEGIN
    SELECT * INTO s FROM cleaned_shops WHERE place_id = p_place;
    v_phone := _norm_phone(s.phone);
    v_domain := _norm_domain(coalesce(s.website_domain, s.website));
    IF v_phone IS NOT NULL THEN
        INSERT INTO dnc_registry (phone, shop_name, reason, blocked_by, source_lead_id)
        VALUES (v_phone, s.shop_name, p_reason, _actor(), p_lead) ON CONFLICT DO NOTHING;
        GET DIAGNOSTICS v_k = ROW_COUNT; v_n := v_n + v_k;
    END IF;
    IF v_domain IS NOT NULL THEN
        INSERT INTO dnc_registry (website_domain, shop_name, reason, blocked_by, source_lead_id)
        VALUES (v_domain, s.shop_name, p_reason, _actor(), p_lead) ON CONFLICT DO NOTHING;
        GET DIAGNOSTICS v_k = ROW_COUNT; v_n := v_n + v_k;
    END IF;
    IF p_place IS NOT NULL THEN
        INSERT INTO dnc_registry (place_id, shop_name, reason, blocked_by, source_lead_id)
        VALUES (p_place, s.shop_name, p_reason, _actor(), p_lead) ON CONFLICT DO NOTHING;
        GET DIAGNOSTICS v_k = ROW_COUNT; v_n := v_n + v_k;
    END IF;
    RETURN v_n;
END;
$$;

-- "Asked not to be contacted", from any path, means Do-Not-Contact.
CREATE OR REPLACE FUNCTION _crm_leads_dnc_on_refusal()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NEW.lost_reason = 'do_not_contact'
       AND (TG_OP = 'INSERT' OR OLD.lost_reason IS DISTINCT FROM 'do_not_contact') THEN
        PERFORM _dnc_from_place(NEW.place_id, NEW.id, 'Asked not to be contacted');
        NEW.next_follow_up_at := NULL;
    END IF;
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_crm_leads_dnc_on_refusal ON crm_leads;
CREATE TRIGGER trg_crm_leads_dnc_on_refusal
    BEFORE INSERT OR UPDATE OF lost_reason ON crm_leads
    FOR EACH ROW EXECUTE FUNCTION _crm_leads_dnc_on_refusal();

-- Every addition and removal is audited.
CREATE OR REPLACE FUNCTION _dnc_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    r dnc_registry%ROWTYPE;
BEGIN
    r := CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    PERFORM _audit(CASE WHEN TG_OP = 'DELETE' THEN 'dnc_remove' ELSE 'dnc_add' END, 'dnc', r.id::text,
        jsonb_strip_nulls(jsonb_build_object(
            'phone', r.phone, 'website', r.website_domain, 'place_id', r.place_id, 'shop_name', r.shop_name,
            'reason', CASE WHEN TG_OP = 'DELETE'
                           THEN nullif(current_setting('citypulse.reason', true), '')
                           ELSE r.reason END)));
    RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS trg_dnc_audit ON dnc_registry;
CREATE TRIGGER trg_dnc_audit AFTER INSERT OR DELETE ON dnc_registry
    FOR EACH ROW EXECUTE FUNCTION _dnc_audit();

-- Removal only through dnc_remove (admin + reason).
DROP POLICY IF EXISTS admin_full_access_dnc ON dnc_registry;
REVOKE UPDATE, DELETE, TRUNCATE ON dnc_registry FROM authenticated, anon;

-- Add a number or website by hand (e.g. after a "STOP" reply on WhatsApp).
CREATE OR REPLACE FUNCTION dnc_add(p_phone text, p_website text, p_shop_name text DEFAULT NULL, p_reason text DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_phone text := _norm_phone(nullif(btrim(coalesce(p_phone, '')), ''));
    v_domain text := _norm_domain(nullif(btrim(coalesce(p_website, '')), ''));
    v_reason text := coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'Asked not to be contacted');
    v_n integer := 0;
    v_k integer;
BEGIN
    IF NOT is_member() THEN
        RAISE EXCEPTION 'Not allowed.' USING ERRCODE = '42501';
    END IF;
    IF nullif(btrim(coalesce(p_website, '')), '') IS NOT NULL AND v_domain IS NULL THEN
        RAISE EXCEPTION 'That website is shared by many businesses (like Instagram), so it can''t be blocked. Add the phone number instead.'
            USING ERRCODE = '22023';
    END IF;
    IF v_phone IS NULL AND v_domain IS NULL THEN
        RAISE EXCEPTION 'Enter a phone number or a website.' USING ERRCODE = '22023';
    END IF;
    IF v_phone IS NOT NULL THEN
        INSERT INTO dnc_registry (phone, shop_name, reason, blocked_by)
        VALUES (v_phone, nullif(btrim(coalesce(p_shop_name, '')), ''), left(v_reason, 300), auth.uid())
        ON CONFLICT DO NOTHING;
        GET DIAGNOSTICS v_k = ROW_COUNT; v_n := v_n + v_k;
    END IF;
    IF v_domain IS NOT NULL THEN
        INSERT INTO dnc_registry (website_domain, shop_name, reason, blocked_by)
        VALUES (v_domain, nullif(btrim(coalesce(p_shop_name, '')), ''), left(v_reason, 300), auth.uid())
        ON CONFLICT DO NOTHING;
        GET DIAGNOSTICS v_k = ROW_COUNT; v_n := v_n + v_k;
    END IF;
    RETURN v_n;
END;
$$;

CREATE OR REPLACE FUNCTION dnc_remove(p_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can remove a Do-Not-Contact entry.' USING ERRCODE = '42501';
    END IF;
    IF char_length(btrim(coalesce(p_reason, ''))) < 3 THEN
        RAISE EXCEPTION 'Say why this entry is being removed.' USING ERRCODE = '22023';
    END IF;
    PERFORM set_config('citypulse.reason', left(btrim(p_reason), 300), true);
    DELETE FROM dnc_registry WHERE id = p_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'That entry was already removed.' USING ERRCODE = 'P0002';
    END IF;
    PERFORM set_config('citypulse.reason', '', true);
END;
$$;

-- Paged, searchable list for Settings.
CREATE OR REPLACE FUNCTION dnc_list(p_search text DEFAULT NULL, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
RETURNS TABLE (id uuid, phone text, website_domain text, place_id text, shop_name text, reason text,
               blocked_at timestamptz, blocked_by_name text, total bigint)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT d.id, d.phone::text, d.website_domain::text, d.place_id::text, d.shop_name, d.reason, d.blocked_at,
           (SELECT coalesce(nullif(p.full_name, ''), 'A teammate') FROM profiles p WHERE p.id = d.blocked_by),
           count(*) OVER ()
    FROM dnc_registry d
    WHERE is_member()
      AND (nullif(btrim(coalesce(p_search, '')), '') IS NULL
           OR d.phone ILIKE '%' || btrim(p_search) || '%'
           OR d.website_domain ILIKE '%' || btrim(p_search) || '%'
           OR d.shop_name ILIKE '%' || btrim(p_search) || '%')
    ORDER BY d.blocked_at DESC, d.id
    LIMIT least(greatest(coalesce(p_limit, 50), 1), 200) OFFSET greatest(coalesce(p_offset, 0), 0)
$$;

-- Is this place's business on the list?
CREATE OR REPLACE FUNCTION _place_dnc(p_place text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1 FROM dnc_registry d
        LEFT JOIN cleaned_shops s ON s.place_id = p_place
        WHERE d.place_id = p_place
           OR (s.phone IS NOT NULL AND d.phone = _norm_phone(s.phone))
           OR (s.website_domain IS NOT NULL AND d.website_domain = s.website_domain)
    )
$$;

-- ---------------------------------------------------------------------------
-- 3. Where and when each business was first found
-- ---------------------------------------------------------------------------
ALTER TABLE cleaned_shops
    ADD COLUMN IF NOT EXISTS source text,
    ADD COLUMN IF NOT EXISTS first_seen_at timestamptz,
    ADD COLUMN IF NOT EXISTS first_seen_by uuid REFERENCES profiles(id) ON DELETE SET NULL;

UPDATE cleaned_shops s
SET source = coalesce(s.source, CASE r.source
                 WHEN 'selenium_fallback' THEN 'google_maps_browser'
                 WHEN 'duplicate_review' THEN 'duplicate_review'
                 ELSE 'google_maps' END),
    first_seen_at = coalesce(s.first_seen_at, run.started_at, r.scraped_at, s.cleaned_at),
    first_seen_by = coalesce(s.first_seen_by, (SELECT p.id FROM profiles p WHERE p.id = coalesce(run.created_by, r.created_by)))
FROM cleaned_shops s2
LEFT JOIN raw_scrapes r ON r.id = s2.raw_scrape_id
LEFT JOIN pipeline_runs run ON run.id = s2.first_seen_run_id
WHERE s2.place_id = s.place_id;
UPDATE cleaned_shops SET source = 'google_maps' WHERE source IS NULL;
UPDATE cleaned_shops SET first_seen_at = coalesce(cleaned_at, now()) WHERE first_seen_at IS NULL;

ALTER TABLE cleaned_shops ALTER COLUMN first_seen_at SET DEFAULT now();
ALTER TABLE cleaned_shops DROP CONSTRAINT IF EXISTS cleaned_shops_source_valid;
ALTER TABLE cleaned_shops ADD CONSTRAINT cleaned_shops_source_valid
    CHECK (source IS NULL OR source IN ('google_maps', 'google_maps_browser', 'duplicate_review', 'manual'));

-- A re-scrape refreshes the details but never the first-seen facts.
CREATE OR REPLACE FUNCTION _cleaned_shops_keep_first_seen()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.source := coalesce(OLD.source, NEW.source);
    NEW.first_seen_at := coalesce(OLD.first_seen_at, NEW.first_seen_at);
    NEW.first_seen_by := coalesce(OLD.first_seen_by, NEW.first_seen_by);
    NEW.first_seen_run_id := coalesce(OLD.first_seen_run_id, NEW.first_seen_run_id);
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_cleaned_shops_keep_first_seen ON cleaned_shops;
CREATE TRIGGER trg_cleaned_shops_keep_first_seen BEFORE UPDATE ON cleaned_shops
    FOR EACH ROW EXECUTE FUNCTION _cleaned_shops_keep_first_seen();

-- Raw results can now be purged without losing the shops cleaned from them.
ALTER TABLE cleaned_shops DROP CONSTRAINT IF EXISTS cleaned_shops_raw_scrape_id_fkey;
ALTER TABLE cleaned_shops ADD CONSTRAINT cleaned_shops_raw_scrape_id_fkey
    FOREIGN KEY (raw_scrape_id) REFERENCES raw_scrapes(id) ON DELETE SET NULL;

-- ---------------------------------------------------------------------------
-- 4. Contact cap (a warning) and team settings
-- ---------------------------------------------------------------------------
ALTER TABLE team_settings
    ADD COLUMN IF NOT EXISTS contact_cap integer NOT NULL DEFAULT 3,
    ADD COLUMN IF NOT EXISTS contact_window_days integer NOT NULL DEFAULT 7,
    ADD COLUMN IF NOT EXISTS retention_last_run timestamptz,
    ADD COLUMN IF NOT EXISTS retention_last_counts jsonb;
ALTER TABLE team_settings DROP CONSTRAINT IF EXISTS team_settings_contact_cap_valid;
ALTER TABLE team_settings ADD CONSTRAINT team_settings_contact_cap_valid
    CHECK (contact_cap BETWEEN 1 AND 20 AND contact_window_days BETWEEN 1 AND 30);
INSERT INTO team_settings (id) VALUES (true) ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION set_contact_cap(p_cap integer, p_days integer)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can change this.' USING ERRCODE = '42501';
    END IF;
    IF p_cap NOT BETWEEN 1 AND 20 OR p_days NOT BETWEEN 1 AND 30 THEN
        RAISE EXCEPTION 'Choose 1–20 attempts over 1–30 days.' USING ERRCODE = '22023';
    END IF;
    UPDATE team_settings SET contact_cap = p_cap, contact_window_days = p_days,
                             updated_at = now(), updated_by = auth.uid()
    WHERE id;
    PERFORM _audit('settings_change', 'team_settings', NULL,
                   jsonb_build_object('contact_cap', p_cap, 'contact_window_days', p_days));
END;
$$;

-- Set when retention blanks a lead lost long ago.
ALTER TABLE crm_leads ADD COLUMN IF NOT EXISTS anonymised_at timestamptz;

CREATE INDEX IF NOT EXISTS idx_lead_activity_lead_type_time ON lead_activity (lead_id, type, created_at DESC);

-- Calls and WhatsApp messages to this lead inside the team's window.
CREATE OR REPLACE FUNCTION _recent_attempts(p_lead uuid)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT count(*)::int FROM lead_activity a
    WHERE a.lead_id = p_lead AND a.type IN ('call', 'whatsapp')
      AND a.created_at > now() - make_interval(days => (SELECT contact_window_days FROM team_settings WHERE id))
$$;

-- Lead cards (search, board, Today) carry the attempt count and DNC flag.
CREATE OR REPLACE FUNCTION _lead_card(l crm_leads)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT to_jsonb(l) - 'column_order' - 'reminded_at' - 'assignment_notified_at'
        || jsonb_build_object(
            'owner', CASE WHEN l.assigned_to IS NULL THEN 'unassigned'
                          WHEN l.assigned_to = auth.uid() THEN 'you'
                          ELSE 'teammate' END,
            'owner_name', (SELECT p.full_name FROM profiles p WHERE p.id = l.assigned_to),
            'recent_attempts', _recent_attempts(l.id),
            'dnc', _place_dnc(l.place_id),
            'cleaned_shops', (
                SELECT jsonb_build_object(
                    'shop_name', s.shop_name, 'phone', s.phone, 'website', s.website,
                    'address', s.address, 'city', s.city, 'niche', s.niche,
                    'rating', s.rating, 'review_count', s.review_count,
                    'thumbnail_url', s.thumbnail_url, 'serpapi_thumbnail', s.serpapi_thumbnail,
                    'data_cid', s.data_cid, 'lat_lng', s.lat_lng::text,
                    'source', s.source, 'first_seen_at', s.first_seen_at
                )
                FROM cleaned_shops s
                WHERE s.place_id = l.place_id
            )
        )
$$;

-- What the lead page shows about compliance. Invoker rights: the caller must
-- be able to see the lead; run details only reach admins (pipeline_runs RLS).
CREATE OR REPLACE FUNCTION lead_compliance(p_lead uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT jsonb_build_object(
        'dnc', _place_dnc(l.place_id),
        'dnc_reason', (SELECT d.reason FROM dnc_registry d WHERE d.place_id = l.place_id
                         OR (s.phone IS NOT NULL AND d.phone = _norm_phone(s.phone))
                         OR (s.website_domain IS NOT NULL AND d.website_domain = s.website_domain)
                       ORDER BY d.blocked_at LIMIT 1),
        'recent_attempts', _recent_attempts(l.id),
        'contact_cap', t.contact_cap,
        'contact_window_days', t.contact_window_days,
        'source', s.source,
        'first_seen_at', s.first_seen_at,
        'first_seen_by', (SELECT coalesce(nullif(p.full_name, ''), 'A teammate') FROM profiles p WHERE p.id = s.first_seen_by),
        'run', (SELECT jsonb_build_object('id', r.id, 'city', r.city, 'niche', r.niche, 'trigger', r.trigger)
                FROM pipeline_runs r WHERE r.id = s.first_seen_run_id),
        'anonymised_at', l.anonymised_at
    )
    FROM crm_leads l
    LEFT JOIN cleaned_shops s ON s.place_id = l.place_id
    CROSS JOIN team_settings t
    WHERE l.id = p_lead AND t.id
$$;

-- ---------------------------------------------------------------------------
-- 5. Export: admins only, logged in the same call
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION export_leads(p jsonb DEFAULT '{}'::jsonb, p_limit integer DEFAULT 5000)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_rows jsonb;
    v_n integer;
    v_lim integer := least(greatest(coalesce(p_limit, 5000), 1), 5000);
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can export leads.' USING ERRCODE = '42501';
    END IF;
    WITH opts AS (SELECT coalesce(nullif(p->>'sort', ''), 'newest') AS sort)
    SELECT coalesce(jsonb_agg(c ORDER BY ord), '[]'::jsonb), count(*)
    INTO v_rows, v_n
    FROM (
        SELECT _lead_card(l) AS c,
               row_number() OVER (ORDER BY
                   CASE WHEN o.sort = 'hottest' THEN l.heat_score END DESC NULLS LAST,
                   CASE WHEN o.sort = 'follow_up' THEN l.next_follow_up_at END ASC NULLS LAST,
                   CASE WHEN o.sort = 'last_contacted' THEN l.last_contacted_at END DESC NULLS LAST,
                   CASE WHEN o.sort = 'oldest' THEN l.created_at END ASC,
                   l.created_at DESC, l.id) AS ord
        FROM _filtered_leads(p, true) l CROSS JOIN opts o
        ORDER BY ord
        LIMIT v_lim
    ) x;
    PERFORM _audit('export', 'leads', NULL,
                   jsonb_build_object('rows', v_n, 'filters', p - 'limit' - 'offset'));
    RETURN v_rows;
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Audit triggers for team changes and deletions
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION _profiles_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        PERFORM _audit('account_created', 'profile', NEW.id::text,
                       jsonb_build_object('email', NEW.email, 'role', NEW.role));
    ELSE
        IF NEW.role IS DISTINCT FROM OLD.role THEN
            PERFORM _audit('role_change', 'profile', NEW.id::text,
                           jsonb_build_object('name', coalesce(NEW.full_name, NEW.email), 'from', OLD.role, 'to', NEW.role));
        END IF;
        IF NEW.active IS DISTINCT FROM OLD.active THEN
            PERFORM _audit(CASE WHEN NEW.active THEN 'member_activate' ELSE 'member_deactivate' END, 'profile',
                           NEW.id::text, jsonb_build_object('name', coalesce(NEW.full_name, NEW.email)));
        END IF;
    END IF;
    RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS trg_profiles_audit ON profiles;
CREATE TRIGGER trg_profiles_audit AFTER INSERT OR UPDATE OF role, active ON profiles
    FOR EACH ROW EXECUTE FUNCTION _profiles_audit();

CREATE OR REPLACE FUNCTION _crm_leads_delete_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF coalesce(current_setting('citypulse.forget', true), '') <> '1' THEN
        PERFORM _audit('lead_delete', 'lead', OLD.id::text, jsonb_build_object(
            'place_id', OLD.place_id,
            'shop_name', (SELECT s.shop_name FROM cleaned_shops s WHERE s.place_id = OLD.place_id),
            'status', OLD.status));
    END IF;
    RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS trg_crm_leads_delete_audit ON crm_leads;
CREATE TRIGGER trg_crm_leads_delete_audit AFTER DELETE ON crm_leads
    FOR EACH ROW EXECUTE FUNCTION _crm_leads_delete_audit();

-- ---------------------------------------------------------------------------
-- 7. Erase request
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION forget_business(p_lead uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    l crm_leads%ROWTYPE;
    s cleaned_shops%ROWTYPE;
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can erase a business.' USING ERRCODE = '42501';
    END IF;
    IF char_length(btrim(coalesce(p_reason, ''))) < 3 THEN
        RAISE EXCEPTION 'Say why this business is being erased.' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO l FROM crm_leads WHERE id = p_lead;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Lead not found.' USING ERRCODE = 'P0002';
    END IF;
    SELECT * INTO s FROM cleaned_shops WHERE place_id = l.place_id;

    -- Keep only what stops it coming back: the suppression keys.
    PERFORM _dnc_from_place(l.place_id, NULL, 'Erasure request');
    PERFORM set_config('citypulse.forget', '1', true);
    DELETE FROM duplicate_candidates WHERE place_id = l.place_id OR match_place_id = l.place_id;
    DELETE FROM crm_leads WHERE id = p_lead;
    DELETE FROM cleaned_shops WHERE place_id = l.place_id;
    PERFORM set_config('citypulse.forget', '', true);

    PERFORM _audit('forget_business', 'lead', p_lead::text, jsonb_build_object(
        'shop_name', s.shop_name, 'city', s.city, 'niche', s.niche, 'reason', left(btrim(p_reason), 300)));
END;
$$;

-- ---------------------------------------------------------------------------
-- 8. Retention
-- ---------------------------------------------------------------------------
-- Raw scrape results after 90 days; run, retry and review logs after 180;
-- leads lost over 12 months ago lose their contact details and notes (name,
-- city, niche, stage, value and reason stay for analytics; place id stays so a
-- re-scrape still treats them as rejected). Do-Not-Contact is never purged.
CREATE OR REPLACE FUNCTION run_retention(p_dry_run boolean DEFAULT false, p_now timestamptz DEFAULT now())
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v jsonb;
    v_raw int; v_runs int; v_dlq int; v_dups int; v_rem int; v_leads int;
    v_lost uuid[];
BEGIN
    SELECT array_agg(l.id) INTO v_lost FROM crm_leads l
    WHERE l.status = 'lost' AND l.anonymised_at IS NULL
      AND coalesce(l.closed_at, l.updated_at) < p_now - interval '12 months';
    v_lost := coalesce(v_lost, '{}');

    IF p_dry_run THEN
        SELECT count(*) INTO v_raw FROM raw_scrapes WHERE scraped_at < p_now - interval '90 days';
        SELECT count(*) INTO v_runs FROM pipeline_runs WHERE started_at < p_now - interval '180 days';
        SELECT count(*) INTO v_dlq FROM dlq_tasks WHERE status IN ('resolved', 'failed') AND updated_at < p_now - interval '180 days';
        SELECT count(*) INTO v_dups FROM duplicate_candidates WHERE status <> 'pending' AND coalesce(reviewed_at, created_at) < p_now - interval '180 days';
        SELECT count(*) INTO v_rem FROM reminder_log WHERE sent_at < p_now - interval '180 days';
        v_leads := cardinality(v_lost);
    ELSE
        DELETE FROM raw_scrapes WHERE scraped_at < p_now - interval '90 days';
        GET DIAGNOSTICS v_raw = ROW_COUNT;
        DELETE FROM pipeline_runs WHERE started_at < p_now - interval '180 days';
        GET DIAGNOSTICS v_runs = ROW_COUNT;
        DELETE FROM dlq_tasks WHERE status IN ('resolved', 'failed') AND updated_at < p_now - interval '180 days';
        GET DIAGNOSTICS v_dlq = ROW_COUNT;
        DELETE FROM duplicate_candidates WHERE status <> 'pending' AND coalesce(reviewed_at, created_at) < p_now - interval '180 days';
        GET DIAGNOSTICS v_dups = ROW_COUNT;
        DELETE FROM reminder_log WHERE sent_at < p_now - interval '180 days';
        GET DIAGNOSTICS v_rem = ROW_COUNT;

        UPDATE cleaned_shops s
        SET phone = NULL, website = NULL, website_domain = NULL, address = NULL, lat_lng = NULL,
            thumbnail_url = NULL, serpapi_thumbnail = NULL
        FROM crm_leads l WHERE l.id = ANY (v_lost) AND s.place_id = l.place_id;
        UPDATE lead_activity SET content = NULL WHERE lead_id = ANY (v_lost) AND content IS NOT NULL;
        UPDATE crm_leads SET lost_note = NULL, anonymised_at = p_now WHERE id = ANY (v_lost);
        v_leads := cardinality(v_lost);
    END IF;

    v := jsonb_build_object('raw_scrapes', v_raw, 'pipeline_runs', v_runs, 'dlq_tasks', v_dlq,
                            'duplicate_candidates', v_dups, 'reminder_log', v_rem, 'leads_blanked', v_leads,
                            'dry_run', p_dry_run);
    IF NOT p_dry_run THEN
        UPDATE team_settings SET retention_last_run = p_now, retention_last_counts = v WHERE id;
        PERFORM _audit('retention_run', 'retention', NULL, v);
    END IF;
    RETURN v;
END;
$$;

-- ---------------------------------------------------------------------------
-- 9. Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION _actor(), _norm_phone(text), _generic_hosts(), _norm_domain(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _audit(text, text, text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION _dnc_from_place(text, uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION _crm_leads_dnc_on_refusal(), _dnc_audit(), _profiles_audit(), _crm_leads_delete_audit(),
                       _audit_log_immutable(), _cleaned_shops_keep_first_seen() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION _place_dnc(text), _recent_attempts(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION dnc_add(text, text, text, text), dnc_remove(uuid, text), dnc_list(text, integer, integer),
                       set_contact_cap(integer, integer), lead_compliance(uuid), export_leads(jsonb, integer),
                       forget_business(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION run_retention(boolean, timestamptz) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION _actor(), _norm_phone(text), _generic_hosts(), _norm_domain(text),
                          _place_dnc(text), _recent_attempts(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION _audit(text, text, text, jsonb), _dnc_from_place(text, uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION dnc_add(text, text, text, text), dnc_remove(uuid, text), dnc_list(text, integer, integer),
                          set_contact_cap(integer, integer), lead_compliance(uuid), export_leads(jsonb, integer),
                          forget_business(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION run_retention(boolean, timestamptz) TO service_role;

-- ---------------------------------------------------------------------------
-- 10. Team functions: record who acted, and audit bulk assignment / settings
-- (bodies unchanged apart from the set_config / _audit lines)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.member_set_role(p_actor uuid, p_user uuid, p_role text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v profiles%ROWTYPE;
BEGIN
    PERFORM _assert_admin(p_actor);
    PERFORM set_config('citypulse.actor', p_actor::text, true);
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
$function$;

CREATE OR REPLACE FUNCTION public.member_reactivate(p_actor uuid, p_user uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
    PERFORM _assert_admin(p_actor);
    PERFORM set_config('citypulse.actor', p_actor::text, true);
    UPDATE profiles SET active = true WHERE id = p_user;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Teammate not found.' USING ERRCODE = 'P0002';
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.member_setup(p_actor uuid, p_user uuid, p_full_name text, p_role text, p_cities text[], p_daily_cap integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
    PERFORM _assert_admin(p_actor);
    PERFORM set_config('citypulse.actor', p_actor::text, true);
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
$function$;

CREATE OR REPLACE FUNCTION public.member_deactivate(p_actor uuid, p_user uuid, p_reassign_to uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v profiles%ROWTYPE;
    v_n integer;
BEGIN
    PERFORM _assert_admin(p_actor);
    PERFORM set_config('citypulse.actor', p_actor::text, true);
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
    PERFORM set_config('citypulse.actor', p_actor::text, true);

    DELETE FROM push_subscriptions WHERE user_id = p_user;
    RETURN v_n;
END;
$function$;

CREATE OR REPLACE FUNCTION public.assign_leads(p_leads uuid[], p_to uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    PERFORM _audit('bulk_assign', 'leads', NULL, jsonb_build_object('count', v_n, 'to', p_to, 'leads', to_jsonb(p_leads[1:50])));
    RETURN v_n;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_leaderboard_visible(p_visible boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    PERFORM _audit('settings_change', 'team_settings', NULL, jsonb_build_object('leaderboard_visible', p_visible));
    RETURN p_visible;
END;
$function$;
