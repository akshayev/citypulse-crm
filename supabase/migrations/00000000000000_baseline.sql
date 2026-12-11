-- CityPulse CRM: baseline schema.
-- Everything a new database needs. Later changes go in new files beside this one.

SET check_function_bodies = false;

CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;

-- Supabase grants new objects to the API roles by default. Switch that off while the
-- schema is created, so that only the grants written below apply.
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON SEQUENCES FROM anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM anon, authenticated, service_role;


-- ==== Types, tables and functions (in dependency order) ====

-- type: lead_status
CREATE TYPE public.lead_status AS ENUM (
    'new',
    'contacted',
    'interested',
    'proposal',
    'negotiating',
    'won',
    'lost'
);

-- function: _actor()
CREATE FUNCTION public._actor() RETURNS uuid
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT coalesce(nullif(current_setting('citypulse.actor', true), '')::uuid, auth.uid())
$$;

-- function: _assert_admin(uuid)
CREATE FUNCTION public._assert_admin(p_actor uuid) RETURNS void
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF p_actor IS NULL OR NOT EXISTS (
        SELECT 1 FROM profiles WHERE id = p_actor AND role = 'admin' AND active
    ) THEN
        RAISE EXCEPTION 'Admin access required.' USING ERRCODE = '42501';
    END IF;
END;
$$;

-- function: _audit(text, text, text, jsonb)
CREATE FUNCTION public._audit(p_action text, p_entity text, p_entity_id text, p_details jsonb DEFAULT '{}'::jsonb) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    INSERT INTO audit_log (actor, action, entity, entity_id, details)
    VALUES ((SELECT p.id FROM profiles p WHERE p.id = _actor()), p_action, p_entity, p_entity_id,
            coalesce(p_details, '{}'::jsonb))
$$;

-- function: _audit_log_immutable()
CREATE FUNCTION public._audit_log_immutable() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    RAISE EXCEPTION 'The audit log can''t be changed.' USING ERRCODE = '42501';
END;
$$;

-- function: _can_work_lead(uuid)
CREATE FUNCTION public._can_work_lead(p_assigned_to uuid) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT auth.uid() IS NOT NULL
       AND is_member()
       AND (is_admin() OR p_assigned_to IS NULL OR p_assigned_to = auth.uid())
$$;

-- function: _cleaned_shops_keep_first_seen()
CREATE FUNCTION public._cleaned_shops_keep_first_seen() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: _crm_leads_delete_audit()
CREATE FUNCTION public._crm_leads_delete_audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: _crm_leads_dnc_on_refusal()
CREATE FUNCTION public._crm_leads_dnc_on_refusal() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: _crm_leads_reopened()
CREATE FUNCTION public._crm_leads_reopened() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF OLD.status = 'lost' AND NEW.status <> 'lost' THEN
        NEW.anonymised_at := NULL;
    END IF;
    RETURN NEW;
END;
$$;

-- function: _distance_m(double precision, double precision, double precision, double precision)
CREATE FUNCTION public._distance_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision) RETURNS double precision
    LANGUAGE sql IMMUTABLE
    SET search_path TO 'public'
    AS $$
    SELECT 2 * 6371000 * asin(sqrt(
        power(sin(radians(lat2 - lat1) / 2), 2)
        + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)
    ))
$$;

-- function: _dnc_audit()
CREATE FUNCTION public._dnc_audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: _dnc_from_place(text, uuid, text)
CREATE FUNCTION public._dnc_from_place(p_place text, p_lead uuid, p_reason text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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



SET default_tablespace = '';

SET default_table_access_method = heap;

-- table: crm_leads
CREATE TABLE public.crm_leads (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    place_id character varying(255),
    heat_score integer,
    reasoning text,
    status public.lead_status DEFAULT 'new'::public.lead_status,
    assigned_to uuid,
    pitch_script text,
    column_order integer DEFAULT 0,
    tags text[] DEFAULT '{}'::text[] NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    next_follow_up_at timestamp with time zone,
    last_contacted_at timestamp with time zone,
    last_outcome text,
    lost_reason text,
    lost_note text,
    deal_value numeric(12,2),
    closed_at timestamp with time zone,
    reminded_at timestamp with time zone,
    assigned_at timestamp with time zone,
    assigned_via text,
    assignment_notified_at timestamp with time zone,
    anonymised_at timestamp with time zone,
    CONSTRAINT crm_leads_assigned_via_valid CHECK (((assigned_via IS NULL) OR (assigned_via = ANY (ARRAY['auto'::text, 'admin'::text, 'claim'::text])))),
    CONSTRAINT crm_leads_deal_value_nonneg CHECK (((deal_value IS NULL) OR (deal_value >= (0)::numeric))),
    CONSTRAINT crm_leads_heat_score_check CHECK (((heat_score >= 0) AND (heat_score <= 100))),
    CONSTRAINT crm_leads_lost_needs_reason CHECK (((status <> 'lost'::public.lead_status) OR (lost_reason IS NOT NULL))),
    CONSTRAINT crm_leads_lost_note_len CHECK (((lost_note IS NULL) OR (char_length(lost_note) <= 500))),
    CONSTRAINT crm_leads_lost_reason_valid CHECK (((lost_reason IS NULL) OR (lost_reason = ANY (ARRAY['not_interested'::text, 'too_expensive'::text, 'has_provider'::text, 'wrong_contact'::text, 'business_closed'::text, 'do_not_contact'::text, 'other'::text]))))
);

-- function: _filtered_leads(jsonb, boolean)
CREATE FUNCTION public._filtered_leads(p jsonb, p_use_status boolean DEFAULT true) RETURNS SETOF public.crm_leads
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $_$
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
$_$;

-- function: _generic_hosts()
CREATE FUNCTION public._generic_hosts() RETURNS text[]
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT ARRAY['instagram.com', 'facebook.com', 'm.facebook.com', 'fb.com', 'fb.me', 'wa.me', 'wa.link',
        'api.whatsapp.com', 'whatsapp.com', 'chat.whatsapp.com', 'linktr.ee', 'bit.ly', 'tinyurl.com', 'beacons.ai',
        'taplink.cc', 'linkin.bio', 'about.me', 'sites.google.com', 'google.com', 'g.page', 'goo.gl',
        'maps.app.goo.gl', 'maps.google.com', 'business.google.com', 'youtube.com', 'youtu.be', 'twitter.com',
        'x.com', 'linkedin.com', 'justdial.com', 'sulekha.com', 'zomato.com', 'swiggy.com', 'practo.com',
        'booksy.com', 'fresha.com', 'urbancompany.com', 'indiamart.com', 'tripadvisor.com', 'tripadvisor.in',
        'magicpin.in', 'nearbuy.com']
$$;

-- function: _is_positive_outcome(jsonb)
CREATE FUNCTION public._is_positive_outcome(p_meta jsonb) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT coalesce(p_meta->>'outcome', '') IN
               ('interested', 'meeting_booked', 'replied_interested', 'met_interested')
        OR (p_meta->>'status_to' = ANY (enum_range(NULL::lead_status)::text[])
            AND p_meta->>'status_from' = ANY (enum_range(NULL::lead_status)::text[])
            AND p_meta->>'status_to' <> 'lost'
            AND (p_meta->>'status_to')::lead_status > 'contacted'::lead_status
            AND (p_meta->>'status_to')::lead_status > (p_meta->>'status_from')::lead_status)
$$;

-- function: _ist_bucket(timestamp with time zone, text)
CREATE FUNCTION public._ist_bucket(p_at timestamp with time zone, p_unit text) RETURNS date
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT CASE WHEN p_unit = 'week'
                THEN date_trunc('week', p_at AT TIME ZONE 'Asia/Kolkata')::date
                ELSE (p_at AT TIME ZONE 'Asia/Kolkata')::date END
$$;

-- function: _ist_today()
CREATE FUNCTION public._ist_today() RETURNS date
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT (now() AT TIME ZONE 'Asia/Kolkata')::date
$$;

-- function: _lead_card(public.crm_leads)
CREATE FUNCTION public._lead_card(l public.crm_leads) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- function: _next_schedule_run(smallint[], time without time zone, timestamp with time zone)
CREATE FUNCTION public._next_schedule_run(p_days smallint[], p_time time without time zone, p_after timestamp with time zone) RETURNS timestamp with time zone
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT min(((d::date + p_time)::timestamp) AT TIME ZONE 'Asia/Kolkata')
    FROM generate_series((p_after AT TIME ZONE 'Asia/Kolkata')::date,
                         (p_after AT TIME ZONE 'Asia/Kolkata')::date + 7,
                         interval '1 day') d
    WHERE extract(isodow FROM d)::smallint = ANY (p_days)
      AND ((d::date + p_time)::timestamp) AT TIME ZONE 'Asia/Kolkata' > p_after
$$;

-- function: _norm_domain(text)
CREATE FUNCTION public._norm_domain(p text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT CASE WHEN d = '' OR d = ANY (_generic_hosts()) THEN NULL ELSE d END
    FROM (SELECT lower(btrim(split_part(split_part(split_part(regexp_replace(regexp_replace(coalesce(p, ''),
              '^\s*https?://', '', 'i'), '^www\.', '', 'i'), '/', 1), '?', 1), '#', 1))) AS d) x
$$;

-- function: _norm_phone(text)
CREATE FUNCTION public._norm_phone(p text) RETURNS text
    LANGUAGE plpgsql IMMUTABLE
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

-- function: _normalize_cities(text[])
CREATE FUNCTION public._normalize_cities(p_cities text[]) RETURNS text[]
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT coalesce(array_agg(DISTINCT c ORDER BY c), '{}')
    FROM (SELECT lower(btrim(x)) AS c FROM unnest(coalesce(p_cities, '{}')) x) t
    WHERE c <> '' AND char_length(c) <= 80
$$;

-- function: _pick_auto_rep(text)
CREATE FUNCTION public._pick_auto_rep(p_city text) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: _place_dnc(text)
CREATE FUNCTION public._place_dnc(p_place text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT EXISTS (
        SELECT 1 FROM dnc_registry d
        LEFT JOIN cleaned_shops s ON s.place_id = p_place
        WHERE d.place_id = p_place
           OR (s.phone IS NOT NULL AND d.phone = _norm_phone(s.phone))
           OR (s.website_domain IS NOT NULL AND d.website_domain = s.website_domain)
    )
$$;

-- function: _plan_date(date)
CREATE FUNCTION public._plan_date(p_date date) RETURNS date
    LANGUAGE plpgsql STABLE
    SET search_path TO 'public'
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

-- function: _profiles_audit()
CREATE FUNCTION public._profiles_audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: _recent_attempts(uuid)
CREATE FUNCTION public._recent_attempts(p_lead uuid) RETURNS integer
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT count(*)::int FROM lead_activity a
    WHERE a.lead_id = p_lead AND a.type IN ('call', 'whatsapp')
      AND a.created_at > now() - make_interval(days => (SELECT contact_window_days FROM team_settings WHERE id))
$$;

-- function: _sales_breakdown(uuid, timestamp with time zone, timestamp with time zone, text)
CREATE FUNCTION public._sales_breakdown(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone, p_dim text) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- function: _sales_kpis(uuid, timestamp with time zone, timestamp with time zone)
CREATE FUNCTION public._sales_kpis(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- function: _scrape_schedules_before()
CREATE FUNCTION public._scrape_schedules_before() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
BEGIN
    NEW.city := regexp_replace(btrim(NEW.city), '\s+', ' ', 'g');
    NEW.days := ARRAY(SELECT DISTINCT unnest(NEW.days) ORDER BY 1);
    NEW.run_at := date_trunc('minute', NEW.run_at);
    NEW.updated_at := now();

    IF TG_OP = 'INSERT' THEN
        IF (SELECT count(*) FROM scrape_schedules) >= 20 THEN
            RAISE EXCEPTION 'You can have at most 20 scheduled scrapes.' USING ERRCODE = '22023';
        END IF;
    END IF;

    IF TG_OP = 'INSERT'
       OR NEW.days IS DISTINCT FROM OLD.days
       OR NEW.run_at IS DISTINCT FROM OLD.run_at
       OR NEW.enabled IS DISTINCT FROM OLD.enabled THEN
        NEW.next_run_at := CASE WHEN NEW.enabled
                                THEN _next_schedule_run(NEW.days, NEW.run_at, now()) END;
    END IF;
    RETURN NEW;
END;
$$;

-- function: assign_leads(uuid[], uuid)
CREATE FUNCTION public.assign_leads(p_leads uuid[], p_to uuid) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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
    PERFORM _audit('bulk_assign', 'leads', NULL, jsonb_build_object('count', v_n, 'to', p_to, 'leads', to_jsonb(p_leads[1:50])));
    RETURN v_n;
END;
$$;

-- function: auto_assign_pool(integer)
CREATE FUNCTION public.auto_assign_pool(p_limit integer DEFAULT 500) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: check_in_visit(uuid, double precision, double precision, double precision)
CREATE FUNCTION public.check_in_visit(p_lead uuid, p_lat double precision, p_lng double precision, p_accuracy_m double precision DEFAULT NULL::double precision) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: claim_daily_digests(timestamp with time zone)
CREATE FUNCTION public.claim_daily_digests(p_now timestamp with time zone DEFAULT now()) RETURNS TABLE(user_id uuid, overdue bigint, today bigint)
    LANGUAGE sql
    SET search_path TO 'public'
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

-- table: dlq_tasks
CREATE TABLE public.dlq_tasks (
    task_id uuid DEFAULT gen_random_uuid() NOT NULL,
    task_type character varying(50) NOT NULL,
    payload jsonb NOT NULL,
    error_message text,
    retry_count integer DEFAULT 0,
    max_retries integer DEFAULT 5,
    next_retry_at timestamp with time zone,
    status character varying(20) DEFAULT 'pending'::character varying,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    locked_until timestamp with time zone
);

-- function: claim_dlq_tasks(integer, interval)
CREATE FUNCTION public.claim_dlq_tasks(p_limit integer DEFAULT 10, p_lease interval DEFAULT '00:15:00'::interval) RETURNS SETOF public.dlq_tasks
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    WITH picked AS (
        SELECT t.task_id
        FROM dlq_tasks t
        WHERE (t.status = 'pending' AND t.next_retry_at <= now())
           OR (t.status = 'retrying' AND (t.locked_until IS NULL OR t.locked_until < now()))
        ORDER BY t.next_retry_at
        LIMIT greatest(1, least(p_limit, 100))
        FOR UPDATE SKIP LOCKED
    )
    UPDATE dlq_tasks t
    SET status = 'retrying', locked_until = now() + p_lease, updated_at = now()
    FROM picked
    WHERE t.task_id = picked.task_id
    RETURNING t.*
$$;

-- function: claim_due_reminders(timestamp with time zone)
CREATE FUNCTION public.claim_due_reminders(p_now timestamp with time zone DEFAULT now()) RETURNS TABLE(user_id uuid, lead_id uuid, shop_name text, last_outcome text, next_follow_up_at timestamp with time zone)
    LANGUAGE sql
    SET search_path TO 'public'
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

-- function: claim_due_schedules(integer)
CREATE FUNCTION public.claim_due_schedules(p_limit integer DEFAULT 5) RETURNS TABLE(id uuid, city text, niche text, target integer, created_by uuid, due_at timestamp with time zone, next_run_at timestamp with time zone, missed boolean)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    WITH due AS (
        SELECT s.id, s.next_run_at AS due_at
        FROM scrape_schedules s
        WHERE s.enabled AND s.next_run_at <= now()
        ORDER BY s.next_run_at
        LIMIT greatest(1, least(p_limit, 50))
        FOR UPDATE SKIP LOCKED
    ), moved AS (
        UPDATE scrape_schedules s
        SET next_run_at = _next_schedule_run(s.days, s.run_at, now()),
            last_run_at = now()
        FROM due
        WHERE s.id = due.id
        RETURNING s.id, s.city, s.niche, s.target, s.created_by, due.due_at, s.next_run_at
    )
    SELECT m.id, m.city, m.niche, m.target, m.created_by, m.due_at, m.next_run_at,
           (now() - m.due_at) > interval '6 hours'
    FROM moved m
$$;

-- function: claim_lead(uuid)
CREATE FUNCTION public.claim_lead(p_lead uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: claim_new_assignments(timestamp with time zone)
CREATE FUNCTION public.claim_new_assignments(p_now timestamp with time zone DEFAULT now()) RETURNS TABLE(user_id uuid, lead_count bigint, lead_id uuid, shop_name text)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: classify_scrape_candidates(jsonb, real, real)
CREATE FUNCTION public.classify_scrape_candidates(p jsonb, p_similarity real DEFAULT 0.8, p_distance_m real DEFAULT 75) RETURNS TABLE(place_id text, verdict text, match_place_id text, similarity real, distance_m real)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'public', 'extensions'
    AS $$
BEGIN
    RETURN QUERY
    WITH c AS (
        SELECT
            x->>'place_id'                     AS pid,
            NULLIF(x->>'data_cid', '')         AS cid,
            lower(COALESCE(x->>'name', ''))    AS lname,
            NULLIF(x->>'phone_norm', '')       AS phone,
            NULLIF(lower(x->>'domain'), '')    AS domain,
            NULLIF(x->>'lat', '')::float8      AS lat,
            NULLIF(x->>'lng', '')::float8      AS lng,
            t.ord
        FROM jsonb_array_elements(p) WITH ORDINALITY AS t(x, ord)
    )
    SELECT c.pid, v.verdict, v.match_place_id, v.similarity, v.distance_m
    FROM c
    CROSS JOIN LATERAL (
        SELECT q.verdict, q.match_place_id, q.similarity, q.distance_m
        FROM (
            -- 1. Do-not-contact (phone, domain or Google place id)
            (SELECT 1 AS prio, 'dnc'::text AS verdict, NULL::text AS match_place_id,
                    NULL::real AS similarity, NULL::real AS distance_m
             FROM dnc_registry d
             WHERE d.place_id = c.pid
                OR (c.phone IS NOT NULL AND d.phone = c.phone)
                OR (c.domain IS NOT NULL AND d.website_domain = c.domain)
             LIMIT 1)
            UNION ALL
            -- 2. Rejected (lost) lead
            (SELECT 2, 'rejected', l.place_id::text, NULL::real, NULL::real
             FROM crm_leads l
             JOIN cleaned_shops s ON s.place_id = l.place_id
             WHERE l.status = 'lost'
               AND (l.place_id = c.pid OR (c.cid IS NOT NULL AND s.data_cid = c.cid))
             LIMIT 1)
            UNION ALL
            -- 3. Already known (or already held / discarded in duplicate review)
            (SELECT 3, 'existing', s.place_id::text, NULL::real, NULL::real
             FROM cleaned_shops s
             WHERE s.place_id = c.pid OR (c.cid IS NOT NULL AND s.data_cid = c.cid)
             LIMIT 1)
            UNION ALL
            (SELECT 3, 'existing', dc.match_place_id::text, NULL::real, NULL::real
             FROM duplicate_candidates dc
             WHERE dc.place_id = c.pid AND dc.status IN ('pending', 'discarded')
             LIMIT 1)
            UNION ALL
            -- 4. Sure duplicate: same phone number as another shop
            (SELECT 4, 'duplicate', s.place_id::text, NULL::real, NULL::real
             FROM cleaned_shops s
             WHERE s.place_id <> c.pid
               AND c.phone IS NOT NULL AND s.phone = c.phone
             LIMIT 1)
            UNION ALL
            -- 5a. Possible duplicate: very similar name, very close by
            (SELECT 5, 'possible_duplicate', g.place_id, g.sim, g.dist
             FROM (
                 SELECT s.place_id::text AS place_id,
                        extensions.similarity(lower(s.shop_name), c.lname)::real AS sim,
                        (6371000 * 2 * asin(sqrt(
                            power(sin(radians(s.lat_lng[0] - c.lat) / 2), 2)
                            + cos(radians(c.lat)) * cos(radians(s.lat_lng[0]))
                              * power(sin(radians(s.lat_lng[1] - c.lng) / 2), 2)
                        )))::real AS dist
                 FROM cleaned_shops s
                 WHERE c.lat IS NOT NULL AND c.lng IS NOT NULL
                   AND s.lat_lng IS NOT NULL
                   AND s.place_id <> c.pid
                   AND c.lname <> ''
                   AND lower(s.shop_name) % c.lname
                   AND s.lat_lng[0] BETWEEN c.lat - (p_distance_m / 111000.0) * 2
                                        AND c.lat + (p_distance_m / 111000.0) * 2
                   AND s.lat_lng[1] BETWEEN c.lng - (p_distance_m / 111000.0) * 3
                                        AND c.lng + (p_distance_m / 111000.0) * 3
             ) g
             WHERE g.sim >= p_similarity AND g.dist <= p_distance_m
             ORDER BY g.sim DESC, g.dist ASC
             LIMIT 1)
            UNION ALL
            -- 5b. Possible duplicate: same website (e.g. branches of one chain)
            (SELECT 6, 'possible_duplicate', s.place_id::text,
                    extensions.similarity(lower(s.shop_name), c.lname)::real,
                    CASE WHEN c.lat IS NOT NULL AND s.lat_lng IS NOT NULL THEN
                        (6371000 * 2 * asin(sqrt(
                            power(sin(radians(s.lat_lng[0] - c.lat) / 2), 2)
                            + cos(radians(c.lat)) * cos(radians(s.lat_lng[0]))
                              * power(sin(radians(s.lat_lng[1] - c.lng) / 2), 2)
                        )))::real
                    END
             FROM cleaned_shops s
             WHERE s.place_id <> c.pid
               AND c.domain IS NOT NULL AND s.website_domain = c.domain
             LIMIT 1)
            UNION ALL
            (SELECT 9, 'new', NULL::text, NULL::real, NULL::real)
        ) q
        ORDER BY q.prio
        LIMIT 1
    ) v
    ORDER BY c.ord;
END;
$$;

-- function: crm_leads_assignment()
CREATE FUNCTION public.crm_leads_assignment() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: crm_leads_stage_fields()
CREATE FUNCTION public.crm_leads_stage_fields() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
BEGIN
    IF NEW.status IN ('won', 'lost') THEN
        IF TG_OP = 'INSERT' OR OLD.status IS DISTINCT FROM NEW.status THEN
            NEW.closed_at := now();
        END IF;
        NEW.next_follow_up_at := NULL;
    ELSE
        NEW.closed_at := NULL;
        NEW.lost_reason := NULL;
        NEW.lost_note := NULL;
    END IF;
    RETURN NEW;
END;
$$;

-- function: delete_push_subscription(text)
CREATE FUNCTION public.delete_push_subscription(p_endpoint text) RETURNS void
    LANGUAGE sql
    SET search_path TO 'public'
    AS $$
    DELETE FROM push_subscriptions WHERE endpoint = p_endpoint AND user_id = auth.uid();
$$;

-- function: dlq_fail_retry(uuid, text)
CREATE FUNCTION public.dlq_fail_retry(p_task uuid, p_error text) RETURNS text
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    UPDATE dlq_tasks t
    SET retry_count = t.retry_count + 1,
        status = CASE WHEN t.retry_count + 1 >= t.max_retries THEN 'failed' ELSE 'pending' END,
        next_retry_at = now() + make_interval(secs => 30 * power(2, t.retry_count + 1)),
        error_message = left(coalesce(p_error, 'Unknown error'), 2000),
        locked_until = NULL,
        updated_at = now()
    WHERE t.task_id = p_task
    RETURNING t.status
$$;

-- function: dnc_add(text, text, text, text)
CREATE FUNCTION public.dnc_add(p_phone text, p_website text, p_shop_name text DEFAULT NULL::text, p_reason text DEFAULT NULL::text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: dnc_list(text, integer, integer)
CREATE FUNCTION public.dnc_list(p_search text DEFAULT NULL::text, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0) RETURNS TABLE(id uuid, phone text, website_domain text, place_id text, shop_name text, reason text, blocked_at timestamp with time zone, blocked_by_name text, total bigint)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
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
$_$;

-- function: dnc_remove(uuid, text)
CREATE FUNCTION public.dnc_remove(p_id uuid, p_reason text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: export_leads(jsonb, integer)
CREATE FUNCTION public.export_leads(p jsonb DEFAULT '{}'::jsonb, p_limit integer DEFAULT 5000) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: forget_business(uuid, text)
CREATE FUNCTION public.forget_business(p_lead uuid, p_reason text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: gemini_quota_available(integer)
CREATE FUNCTION public.gemini_quota_available(max_calls integer) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT COALESCE((SELECT gemini_calls FROM daily_api_usage WHERE date = CURRENT_DATE), 0) < max_calls;
$$;

-- function: increment_gemini_calls(integer)
CREATE FUNCTION public.increment_gemini_calls(max_calls integer) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    current_calls INTEGER;
BEGIN
    INSERT INTO daily_api_usage (date, gemini_calls, scraper_runs)
    VALUES (CURRENT_DATE, 1, 0)
    ON CONFLICT (date) DO UPDATE
    SET gemini_calls = daily_api_usage.gemini_calls + 1
    RETURNING gemini_calls INTO current_calls;

    IF current_calls > max_calls THEN
        -- Revert increment if it exceeded quota
        UPDATE daily_api_usage SET gemini_calls = gemini_calls - 1 WHERE date = CURRENT_DATE;
        RETURN FALSE;
    END IF;
    RETURN TRUE;
END;
$$;

-- function: increment_scraper_runs(integer)
CREATE FUNCTION public.increment_scraper_runs(max_runs integer) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    current_runs INTEGER;
BEGIN
    INSERT INTO daily_api_usage (date, gemini_calls, scraper_runs)
    VALUES (CURRENT_DATE, 0, 1)
    ON CONFLICT (date) DO UPDATE
    SET scraper_runs = daily_api_usage.scraper_runs + 1
    RETURNING scraper_runs INTO current_runs;

    IF current_runs > max_runs THEN
        -- Revert increment if it exceeded quota
        UPDATE daily_api_usage SET scraper_runs = scraper_runs - 1 WHERE date = CURRENT_DATE;
        RETURN FALSE;
    END IF;
    RETURN TRUE;
END;
$$;

-- function: is_admin()
CREATE FUNCTION public.is_admin() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND active AND role = 'admin')
$$;

-- function: is_member()
CREATE FUNCTION public.is_member() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND active)
$$;

-- function: lead_compliance(uuid)
CREATE FUNCTION public.lead_compliance(p_lead uuid) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- function: lead_counts(jsonb)
CREATE FUNCTION public.lead_counts(p jsonb DEFAULT '{}'::jsonb) RETURNS TABLE(status public.lead_status, n bigint, avg_heat numeric)
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    SELECT l.status, count(*), round(avg(l.heat_score), 1)
    FROM _filtered_leads(p, false) l
    GROUP BY l.status
$$;

-- function: lead_filter_options()
CREATE FUNCTION public.lead_filter_options() RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
    WITH city AS (
        SELECT mode() WITHIN GROUP (ORDER BY btrim(s.city)) AS name, count(*) AS n
        FROM cleaned_shops s
        WHERE btrim(coalesce(s.city, '')) <> ''
        GROUP BY lower(btrim(s.city))
    ), niche AS (
        SELECT mode() WITHIN GROUP (ORDER BY btrim(s.niche)) AS name, count(*) AS n
        FROM cleaned_shops s
        WHERE btrim(coalesce(s.niche, '')) <> ''
        GROUP BY lower(btrim(s.niche))
    )
    SELECT jsonb_build_object(
        'cities', coalesce((SELECT jsonb_agg(jsonb_build_object('name', name, 'n', n) ORDER BY lower(name)) FROM city), '[]'::jsonb),
        'niches', coalesce((SELECT jsonb_agg(jsonb_build_object('name', name, 'n', n) ORDER BY lower(name)) FROM niche), '[]'::jsonb)
    )
$$;

-- function: list_team()
CREATE FUNCTION public.list_team() RETURNS TABLE(id uuid, full_name text, email text, role text, active boolean, cities text[], daily_cap integer, status text, invited_at timestamp with time zone, last_sign_in_at timestamp with time zone, created_at timestamp with time zone, open_leads bigint, auto_today bigint, won_this_month bigint)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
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
                -- Opening the invite link confirms the email; they have joined
                -- only once the app has recorded a password.
                WHEN u.invited_at IS NOT NULL
                     AND coalesce(u.raw_user_meta_data->>'password_set', '') <> 'true' THEN 'invited'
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

-- function: log_lead_assignment()
CREATE FUNCTION public.log_lead_assignment() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: log_lead_outcome(uuid, text, text, text, timestamp with time zone, public.lead_status, text, text, numeric)
CREATE FUNCTION public.log_lead_outcome(p_lead uuid, p_channel text, p_outcome text, p_note text DEFAULT NULL::text, p_next_follow_up timestamp with time zone DEFAULT NULL::timestamp with time zone, p_status public.lead_status DEFAULT NULL::public.lead_status, p_lost_reason text DEFAULT NULL::text, p_lost_note text DEFAULT NULL::text, p_deal_value numeric DEFAULT NULL::numeric) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: log_lead_status_change()
CREATE FUNCTION public.log_lead_status_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF NEW.status IS DISTINCT FROM OLD.status THEN
        INSERT INTO lead_activity (lead_id, type, content, meta, created_by)
        VALUES (NEW.id, 'status_change',
                format('Status changed from %s to %s', OLD.status, NEW.status),
                jsonb_build_object('from', OLD.status, 'to', NEW.status), auth.uid());
    END IF;
    RETURN NEW;
END;
$$;

-- function: map_leads(jsonb, boolean, integer)
CREATE FUNCTION public.map_leads(p_filters jsonb DEFAULT '{}'::jsonb, p_include_closed boolean DEFAULT false, p_limit integer DEFAULT 3000) RETURNS TABLE(id uuid, shop_name text, lat double precision, lng double precision, status public.lead_status, heat_score integer, assigned_to uuid, owner text, owner_name text, next_follow_up_at timestamp with time zone, phone text, address text, city text, niche text, in_plan_today boolean, dnc boolean, recent_attempts integer)
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- function: member_deactivate(uuid, uuid, uuid)
CREATE FUNCTION public.member_deactivate(p_actor uuid, p_user uuid, p_reassign_to uuid) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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
$$;

-- function: member_reactivate(uuid, uuid)
CREATE FUNCTION public.member_reactivate(p_actor uuid, p_user uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    PERFORM _assert_admin(p_actor);
    PERFORM set_config('citypulse.actor', p_actor::text, true);
    UPDATE profiles SET active = true WHERE id = p_user;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Teammate not found.' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

-- function: member_set_role(uuid, uuid, text)
CREATE FUNCTION public.member_set_role(p_actor uuid, p_user uuid, p_role text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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
$$;

-- function: member_setup(uuid, uuid, text, text, text[], integer)
CREATE FUNCTION public.member_setup(p_actor uuid, p_user uuid, p_full_name text, p_role text, p_cities text[], p_daily_cap integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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
$$;

-- function: merge_lead_tags(text[], text[])
CREATE FUNCTION public.merge_lead_tags(p_place_ids text[], p_tags text[]) RETURNS void
    LANGUAGE sql
    AS $$
  UPDATE crm_leads
  SET tags = (SELECT array(SELECT DISTINCT unnest(coalesce(tags, '{}') || p_tags)))
  WHERE place_id = ANY(p_place_ids);
$$;

-- function: plan_add(uuid[], date)
CREATE FUNCTION public.plan_add(p_leads uuid[], p_date date DEFAULT NULL::date) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: plan_remove(uuid, date)
CREATE FUNCTION public.plan_remove(p_lead uuid, p_date date DEFAULT NULL::date) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT is_member() THEN
        RAISE EXCEPTION 'You are not allowed to do that.' USING ERRCODE = '42501';
    END IF;
    DELETE FROM visit_stops
    WHERE user_id = auth.uid() AND plan_date = _plan_date(p_date) AND lead_id = p_lead;
END;
$$;

-- function: plan_reorder(uuid[], date)
CREATE FUNCTION public.plan_reorder(p_leads uuid[], p_date date DEFAULT NULL::date) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: refund_gemini_call()
CREATE FUNCTION public.refund_gemini_call() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    UPDATE daily_api_usage SET gemini_calls = GREATEST(gemini_calls - 1, 0) WHERE date = CURRENT_DATE;
$$;

-- function: release_lead(uuid)
CREATE FUNCTION public.release_lead(p_lead uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: reserve_serpapi_search(integer)
CREATE FUNCTION public.reserve_serpapi_search(max_month integer) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
DECLARE
    used INTEGER;
BEGIN
    -- Serialise reservations so two concurrent runs can't both take the last search.
    PERFORM pg_advisory_xact_lock(hashtext('reserve_serpapi_search'));

    SELECT COALESCE(SUM(serpapi_searches), 0) INTO used
    FROM daily_api_usage
    WHERE date >= date_trunc('month', CURRENT_DATE)::date;

    IF used >= max_month THEN
        RETURN FALSE;
    END IF;

    INSERT INTO daily_api_usage (date, gemini_calls, scraper_runs, serpapi_searches)
    VALUES (CURRENT_DATE, 0, 0, 1)
    ON CONFLICT (date) DO UPDATE
    SET serpapi_searches = daily_api_usage.serpapi_searches + 1,
        updated_at = NOW();
    RETURN TRUE;
END;
$$;

-- function: run_retention(boolean, timestamp with time zone)
CREATE FUNCTION public.run_retention(p_dry_run boolean DEFAULT false, p_now timestamp with time zone DEFAULT now()) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: sales_stats(date, date, uuid)
CREATE FUNCTION public.sales_stats(p_from date, p_to date, p_owner uuid DEFAULT NULL::uuid) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: save_lead_pitch(uuid, text, text)
CREATE FUNCTION public.save_lead_pitch(p_lead uuid, p_text text, p_language text DEFAULT 'en'::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: save_push_subscription(text, text, text, text)
CREATE FUNCTION public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_user_agent text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: scrape_city_suggestions()
CREATE FUNCTION public.scrape_city_suggestions() RETURNS TABLE(city text, leads bigint)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can scrape.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    WITH names AS (
        SELECT lower(regexp_replace(btrim(s.city), '\s+', ' ', 'g')) AS norm, btrim(s.city) AS shown
        FROM cleaned_shops s WHERE nullif(btrim(s.city), '') IS NOT NULL
        UNION ALL
        SELECT a.city_norm, NULL FROM city_areas a
        UNION ALL
        SELECT lower(btrim(c)), NULL FROM profiles p, unnest(p.cities) c WHERE nullif(btrim(c), '') IS NOT NULL
    ), shown AS (
        SELECT n.norm,
               coalesce(mode() WITHIN GROUP (ORDER BY n.shown), initcap(n.norm)) AS shown
        FROM names n GROUP BY n.norm
    )
    SELECT sh.shown,
           (SELECT count(*) FROM crm_leads l JOIN cleaned_shops s ON s.place_id = l.place_id
            WHERE lower(regexp_replace(btrim(s.city), '\s+', ' ', 'g')) = sh.norm)
    FROM shown sh
    ORDER BY 2 DESC, 1
    LIMIT 200;
END;
$$;

-- function: scrape_progress(text, text)
CREATE FUNCTION public.scrape_progress(p_city text, p_niche text) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_norm text := lower(regexp_replace(btrim(coalesce(p_city, '')), '\s+', ' ', 'g'));
    v_whole scrape_cursors%ROWTYPE;
    v_areas integer;
    v_areas_done integer;
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can scrape.' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_whole FROM scrape_cursors c
    WHERE c.city_norm = v_norm AND c.niche = p_niche AND coalesce(c.area, '') = '';
    SELECT count(*) INTO v_areas FROM city_areas a WHERE a.city_norm = v_norm;
    SELECT count(*) INTO v_areas_done FROM scrape_cursors c
    WHERE c.city_norm = v_norm AND c.niche = p_niche AND coalesce(c.area, '') <> '' AND c.exhausted;

    RETURN jsonb_build_object(
        'searched', v_whole.id IS NOT NULL,
        'city_exhausted', coalesce(v_whole.exhausted, false),
        'areas', v_areas,
        'areas_done', v_areas_done,
        'used_up', coalesce(v_whole.exhausted, false) AND v_areas > 0 AND v_areas_done >= v_areas,
        'pages_fetched', coalesce(v_whole.pages_fetched, 0)
            + coalesce((SELECT sum(c.pages_fetched) FROM scrape_cursors c
                        WHERE c.city_norm = v_norm AND c.niche = p_niche AND coalesce(c.area, '') <> ''), 0),
        'last_run_at', (SELECT max(c.last_run_at) FROM scrape_cursors c
                        WHERE c.city_norm = v_norm AND c.niche = p_niche)
    );
END;
$$;

-- function: search_leads(jsonb)
CREATE FUNCTION public.search_leads(p jsonb DEFAULT '{}'::jsonb) RETURNS TABLE(lead jsonb, total_count bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- function: set_contact_cap(integer, integer)
CREATE FUNCTION public.set_contact_cap(p_cap integer, p_days integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: set_default_app_role()
CREATE FUNCTION public.set_default_app_role() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
    IF NOT (COALESCE(NEW.raw_app_meta_data, '{}'::jsonb) ? 'role') THEN
        NEW.raw_app_meta_data =
            COALESCE(NEW.raw_app_meta_data, '{}'::jsonb)
            || jsonb_build_object('role', 'sales_rep');
    END IF;
    RETURN NEW;
END;
$$;

-- function: set_leaderboard_visible(boolean)
CREATE FUNCTION public.set_leaderboard_visible(p_visible boolean) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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
    PERFORM _audit('settings_change', 'team_settings', NULL, jsonb_build_object('leaderboard_visible', p_visible));
    RETURN p_visible;
END;
$$;

-- function: snooze_lead(uuid, timestamp with time zone)
CREATE FUNCTION public.snooze_lead(p_lead uuid, p_until timestamp with time zone) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: sync_profile_from_auth()
CREATE FUNCTION public.sync_profile_from_auth() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: team_leaderboard(date, date)
CREATE FUNCTION public.team_leaderboard(p_from date, p_to date) RETURNS TABLE(id uuid, name text, role text, won bigint, revenue numeric, win_rate numeric, calls bigint, whatsapp bigint, visits bigint, checkins_verified bigint, positive bigint, open_leads bigint, overdue bigint)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: today_queue(jsonb)
CREATE FUNCTION public.today_queue(p jsonb DEFAULT '{}'::jsonb) RETURNS TABLE(bucket text, lead jsonb)
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- function: update_member(uuid, text[], integer)
CREATE FUNCTION public.update_member(p_id uuid, p_cities text[], p_daily_cap integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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

-- function: update_updated_at_column()
CREATE FUNCTION public.update_updated_at_column() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$;

-- function: visit_plan(date)
CREATE FUNCTION public.visit_plan(p_date date DEFAULT NULL::date) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public'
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

-- table: audit_log
CREATE TABLE public.audit_log (
    id bigint NOT NULL,
    at timestamp with time zone DEFAULT now() NOT NULL,
    actor uuid,
    action text NOT NULL,
    entity text,
    entity_id text,
    details jsonb DEFAULT '{}'::jsonb NOT NULL
);

-- sequence: audit_log_id_seq
ALTER TABLE public.audit_log ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.audit_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

-- table: city_areas
CREATE TABLE public.city_areas (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    city_norm text NOT NULL,
    area text NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    source text DEFAULT 'ai'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT city_areas_source_check CHECK ((source = ANY (ARRAY['ai'::text, 'manual'::text])))
);

-- table: cleaned_shops
CREATE TABLE public.cleaned_shops (
    place_id character varying(255) NOT NULL,
    shop_name character varying(500) NOT NULL,
    phone character varying(50),
    website text,
    address text,
    city character varying(255),
    niche character varying(255),
    lat_lng point,
    rating numeric(2,1),
    review_count integer DEFAULT 0,
    is_active boolean DEFAULT true,
    raw_scrape_id uuid,
    cleaned_at timestamp with time zone DEFAULT now(),
    thumbnail_url text,
    serpapi_thumbnail text,
    data_cid text,
    website_domain text,
    google_types text[],
    first_seen_run_id uuid,
    source text,
    first_seen_at timestamp with time zone DEFAULT now(),
    first_seen_by uuid,
    CONSTRAINT cleaned_shops_source_valid CHECK (((source IS NULL) OR (source = ANY (ARRAY['google_maps'::text, 'google_maps_browser'::text, 'duplicate_review'::text, 'manual'::text]))))
);

-- table: daily_api_usage
CREATE TABLE public.daily_api_usage (
    date date DEFAULT CURRENT_DATE NOT NULL,
    gemini_calls integer DEFAULT 0,
    scraper_runs integer DEFAULT 0,
    updated_at timestamp with time zone DEFAULT now(),
    serpapi_searches integer DEFAULT 0 NOT NULL
);

-- table: dnc_registry
CREATE TABLE public.dnc_registry (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    phone character varying(50),
    website_domain character varying(500),
    reason text,
    blocked_at timestamp with time zone DEFAULT now(),
    blocked_by uuid,
    place_id character varying(255),
    shop_name text,
    source_lead_id uuid
);

-- table: duplicate_candidates
CREATE TABLE public.duplicate_candidates (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    place_id character varying(255) NOT NULL,
    match_place_id character varying(255),
    item jsonb NOT NULL,
    city text,
    niche text,
    run_id uuid,
    similarity real,
    distance_m real,
    status text DEFAULT 'pending'::text NOT NULL,
    reviewed_by uuid,
    reviewed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT duplicate_candidates_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'kept'::text, 'discarded'::text])))
);

-- table: lead_activity
CREATE TABLE public.lead_activity (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    lead_id uuid NOT NULL,
    type text NOT NULL,
    content text,
    meta jsonb,
    created_by uuid DEFAULT auth.uid(),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT lead_activity_content_check CHECK (((content IS NULL) OR (char_length(content) <= 4000))),
    CONSTRAINT lead_activity_type_check CHECK ((type = ANY (ARRAY['note'::text, 'status_change'::text, 'pitch'::text, 'assignment'::text, 'call'::text, 'whatsapp'::text, 'visit'::text, 'snooze'::text, 'checkin'::text])))
);

-- table: pipeline_runs
CREATE TABLE public.pipeline_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    city character varying(255),
    niche character varying(255),
    status character varying(20) DEFAULT 'queued'::character varying NOT NULL,
    bronze_count integer DEFAULT 0,
    silver_count integer DEFAULT 0,
    gold_count integer DEFAULT 0,
    blocked_count integer DEFAULT 0,
    dq_failed integer DEFAULT 0,
    gemini_calls integer DEFAULT 0,
    groq_calls integer DEFAULT 0,
    llm_cost_usd numeric(12,6) DEFAULT 0,
    error text,
    created_by uuid,
    started_at timestamp with time zone DEFAULT now(),
    finished_at timestamp with time zone,
    target_count integer DEFAULT 20,
    new_count integer DEFAULT 0,
    existing_count integer DEFAULT 0,
    rejected_count integer DEFAULT 0,
    dnc_count integer DEFAULT 0,
    duplicate_count integer DEFAULT 0,
    possible_duplicate_count integer DEFAULT 0,
    searches_used integer DEFAULT 0,
    areas_used text[] DEFAULT '{}'::text[] NOT NULL,
    exhausted boolean DEFAULT false NOT NULL,
    message text,
    trigger text DEFAULT 'manual'::text NOT NULL,
    schedule_id uuid,
    CONSTRAINT pipeline_runs_trigger_valid CHECK ((trigger = ANY (ARRAY['manual'::text, 'schedule'::text, 'retry'::text])))
);

-- table: profiles
CREATE TABLE public.profiles (
    id uuid NOT NULL,
    full_name text,
    email text,
    role text DEFAULT 'sales_rep'::text NOT NULL,
    active boolean DEFAULT true NOT NULL,
    cities text[] DEFAULT '{}'::text[] NOT NULL,
    daily_cap integer DEFAULT 20 NOT NULL,
    invited_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT profiles_cities_max CHECK ((cardinality(cities) <= 50)),
    CONSTRAINT profiles_daily_cap_range CHECK (((daily_cap >= 0) AND (daily_cap <= 200))),
    CONSTRAINT profiles_name_len CHECK (((full_name IS NULL) OR (char_length(full_name) <= 120))),
    CONSTRAINT profiles_role_valid CHECK ((role = ANY (ARRAY['admin'::text, 'sales_rep'::text])))
);

-- table: push_subscriptions
CREATE TABLE public.push_subscriptions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    endpoint text NOT NULL,
    p256dh text NOT NULL,
    auth text NOT NULL,
    user_agent text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_success_at timestamp with time zone,
    failures integer DEFAULT 0 NOT NULL,
    CONSTRAINT push_subscriptions_auth_check CHECK ((char_length(auth) <= 100)),
    CONSTRAINT push_subscriptions_endpoint_check CHECK ((char_length(endpoint) <= 1000)),
    CONSTRAINT push_subscriptions_p256dh_check CHECK ((char_length(p256dh) <= 200)),
    CONSTRAINT push_subscriptions_user_agent_check CHECK ((char_length(user_agent) <= 300))
);

-- table: raw_scrapes
CREATE TABLE public.raw_scrapes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    raw_data jsonb NOT NULL,
    city character varying(255),
    niche character varying(255),
    source character varying(50) DEFAULT 'serpapi'::character varying,
    scraped_at timestamp with time zone DEFAULT now(),
    created_by uuid
);

-- table: reminder_log
CREATE TABLE public.reminder_log (
    user_id uuid NOT NULL,
    day date NOT NULL,
    kind text NOT NULL,
    sent_at timestamp with time zone DEFAULT now() NOT NULL
);

-- table: saved_filters
CREATE TABLE public.saved_filters (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    name text NOT NULL,
    query jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT saved_filters_name_check CHECK (((char_length(name) >= 1) AND (char_length(name) <= 60)))
);

-- table: scrape_cursors
CREATE TABLE public.scrape_cursors (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    city_norm text NOT NULL,
    niche text NOT NULL,
    area text DEFAULT ''::text NOT NULL,
    next_start integer DEFAULT 0 NOT NULL,
    exhausted boolean DEFAULT false NOT NULL,
    pages_fetched integer DEFAULT 0 NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    last_run_at timestamp with time zone,
    backlog jsonb DEFAULT '[]'::jsonb NOT NULL
);

-- table: scrape_schedules
CREATE TABLE public.scrape_schedules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    city text NOT NULL,
    niche text NOT NULL,
    target integer DEFAULT 20 NOT NULL,
    days smallint[] NOT NULL,
    run_at time without time zone NOT NULL,
    enabled boolean DEFAULT true NOT NULL,
    next_run_at timestamp with time zone,
    last_run_at timestamp with time zone,
    last_run_id uuid,
    last_status text,
    created_by uuid DEFAULT auth.uid(),
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT scrape_schedules_city_check CHECK (((char_length(btrim(city)) >= 1) AND (char_length(btrim(city)) <= 120))),
    CONSTRAINT scrape_schedules_days_valid CHECK ((((cardinality(days) >= 1) AND (cardinality(days) <= 7)) AND (days <@ ARRAY[(1)::smallint, (2)::smallint, (3)::smallint, (4)::smallint, (5)::smallint, (6)::smallint, (7)::smallint]))),
    CONSTRAINT scrape_schedules_niche_check CHECK ((niche = ANY (ARRAY['restaurants'::text, 'salons'::text, 'gyms'::text, 'dental clinics'::text, 'real estate agents'::text, 'plumbers'::text, 'electricians'::text, 'auto repair'::text, 'pet stores'::text, 'photography studios'::text, 'tutoring centers'::text, 'yoga studios'::text, 'bakeries'::text, 'laundry services'::text, 'car wash'::text]))),
    CONSTRAINT scrape_schedules_target_check CHECK ((target = ANY (ARRAY[10, 20, 40, 60])))
);

-- table: team_settings
CREATE TABLE public.team_settings (
    id boolean DEFAULT true NOT NULL,
    leaderboard_visible boolean DEFAULT false NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid,
    contact_cap integer DEFAULT 3 NOT NULL,
    contact_window_days integer DEFAULT 7 NOT NULL,
    retention_last_run timestamp with time zone,
    retention_last_counts jsonb,
    CONSTRAINT team_settings_contact_cap_valid CHECK ((((contact_cap >= 1) AND (contact_cap <= 20)) AND ((contact_window_days >= 1) AND (contact_window_days <= 30)))),
    CONSTRAINT team_settings_id_check CHECK (id)
);

-- table: visit_stops
CREATE TABLE public.visit_stops (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    lead_id uuid NOT NULL,
    plan_date date DEFAULT public._ist_today() NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    visited_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

-- ==== Constraints ====

-- constraint: audit_log audit_log_pkey
ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (id);

-- constraint: city_areas city_areas_city_norm_area_key
ALTER TABLE ONLY public.city_areas
    ADD CONSTRAINT city_areas_city_norm_area_key UNIQUE (city_norm, area);

-- constraint: city_areas city_areas_pkey
ALTER TABLE ONLY public.city_areas
    ADD CONSTRAINT city_areas_pkey PRIMARY KEY (id);

-- constraint: cleaned_shops cleaned_shops_pkey
ALTER TABLE ONLY public.cleaned_shops
    ADD CONSTRAINT cleaned_shops_pkey PRIMARY KEY (place_id);

-- constraint: crm_leads crm_leads_pkey
ALTER TABLE ONLY public.crm_leads
    ADD CONSTRAINT crm_leads_pkey PRIMARY KEY (id);

-- constraint: crm_leads crm_leads_place_id_key
ALTER TABLE ONLY public.crm_leads
    ADD CONSTRAINT crm_leads_place_id_key UNIQUE (place_id);

-- constraint: daily_api_usage daily_api_usage_pkey
ALTER TABLE ONLY public.daily_api_usage
    ADD CONSTRAINT daily_api_usage_pkey PRIMARY KEY (date);

-- constraint: dlq_tasks dlq_tasks_pkey
ALTER TABLE ONLY public.dlq_tasks
    ADD CONSTRAINT dlq_tasks_pkey PRIMARY KEY (task_id);

-- constraint: dnc_registry dnc_registry_phone_key
ALTER TABLE ONLY public.dnc_registry
    ADD CONSTRAINT dnc_registry_phone_key UNIQUE (phone);

-- constraint: dnc_registry dnc_registry_pkey
ALTER TABLE ONLY public.dnc_registry
    ADD CONSTRAINT dnc_registry_pkey PRIMARY KEY (id);

-- constraint: dnc_registry dnc_registry_place_id_key
ALTER TABLE ONLY public.dnc_registry
    ADD CONSTRAINT dnc_registry_place_id_key UNIQUE (place_id);

-- constraint: dnc_registry dnc_registry_website_domain_key
ALTER TABLE ONLY public.dnc_registry
    ADD CONSTRAINT dnc_registry_website_domain_key UNIQUE (website_domain);

-- constraint: duplicate_candidates duplicate_candidates_pkey
ALTER TABLE ONLY public.duplicate_candidates
    ADD CONSTRAINT duplicate_candidates_pkey PRIMARY KEY (id);

-- constraint: duplicate_candidates duplicate_candidates_place_id_key
ALTER TABLE ONLY public.duplicate_candidates
    ADD CONSTRAINT duplicate_candidates_place_id_key UNIQUE (place_id);

-- constraint: lead_activity lead_activity_pkey
ALTER TABLE ONLY public.lead_activity
    ADD CONSTRAINT lead_activity_pkey PRIMARY KEY (id);

-- constraint: pipeline_runs pipeline_runs_pkey
ALTER TABLE ONLY public.pipeline_runs
    ADD CONSTRAINT pipeline_runs_pkey PRIMARY KEY (id);

-- constraint: profiles profiles_pkey
ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);

-- constraint: push_subscriptions push_subscriptions_endpoint_key
ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT push_subscriptions_endpoint_key UNIQUE (endpoint);

-- constraint: push_subscriptions push_subscriptions_pkey
ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT push_subscriptions_pkey PRIMARY KEY (id);

-- constraint: raw_scrapes raw_scrapes_pkey
ALTER TABLE ONLY public.raw_scrapes
    ADD CONSTRAINT raw_scrapes_pkey PRIMARY KEY (id);

-- constraint: reminder_log reminder_log_pkey
ALTER TABLE ONLY public.reminder_log
    ADD CONSTRAINT reminder_log_pkey PRIMARY KEY (user_id, day, kind);

-- constraint: saved_filters saved_filters_pkey
ALTER TABLE ONLY public.saved_filters
    ADD CONSTRAINT saved_filters_pkey PRIMARY KEY (id);

-- constraint: scrape_cursors scrape_cursors_city_norm_niche_area_key
ALTER TABLE ONLY public.scrape_cursors
    ADD CONSTRAINT scrape_cursors_city_norm_niche_area_key UNIQUE (city_norm, niche, area);

-- constraint: scrape_cursors scrape_cursors_pkey
ALTER TABLE ONLY public.scrape_cursors
    ADD CONSTRAINT scrape_cursors_pkey PRIMARY KEY (id);

-- constraint: scrape_schedules scrape_schedules_pkey
ALTER TABLE ONLY public.scrape_schedules
    ADD CONSTRAINT scrape_schedules_pkey PRIMARY KEY (id);

-- constraint: team_settings team_settings_pkey
ALTER TABLE ONLY public.team_settings
    ADD CONSTRAINT team_settings_pkey PRIMARY KEY (id);

-- constraint: visit_stops visit_stops_pkey
ALTER TABLE ONLY public.visit_stops
    ADD CONSTRAINT visit_stops_pkey PRIMARY KEY (id);

-- constraint: visit_stops visit_stops_user_id_plan_date_lead_id_key
ALTER TABLE ONLY public.visit_stops
    ADD CONSTRAINT visit_stops_user_id_plan_date_lead_id_key UNIQUE (user_id, plan_date, lead_id);

-- ==== Indexes ====

-- index: idx_audit_log_action_at
CREATE INDEX idx_audit_log_action_at ON public.audit_log USING btree (action, at DESC);

-- index: idx_audit_log_actor_at
CREATE INDEX idx_audit_log_actor_at ON public.audit_log USING btree (actor, at DESC);

-- index: idx_audit_log_at
CREATE INDEX idx_audit_log_at ON public.audit_log USING btree (at DESC);

-- index: idx_cleaned_shops_active
CREATE INDEX idx_cleaned_shops_active ON public.cleaned_shops USING btree (is_active);

-- index: idx_cleaned_shops_city
CREATE INDEX idx_cleaned_shops_city ON public.cleaned_shops USING btree (city);

-- index: idx_cleaned_shops_data_cid
CREATE INDEX idx_cleaned_shops_data_cid ON public.cleaned_shops USING btree (data_cid);

-- index: idx_cleaned_shops_domain
CREATE INDEX idx_cleaned_shops_domain ON public.cleaned_shops USING btree (website_domain);

-- index: idx_cleaned_shops_name_trgm
CREATE INDEX idx_cleaned_shops_name_trgm ON public.cleaned_shops USING gin (lower((shop_name)::text) extensions.gin_trgm_ops);

-- index: idx_cleaned_shops_phone
CREATE INDEX idx_cleaned_shops_phone ON public.cleaned_shops USING btree (phone);

-- index: idx_crm_leads_assigned
CREATE INDEX idx_crm_leads_assigned ON public.crm_leads USING btree (assigned_to);

-- index: idx_crm_leads_assignment_unnotified
CREATE INDEX idx_crm_leads_assignment_unnotified ON public.crm_leads USING btree (assigned_at) WHERE ((assignment_notified_at IS NULL) AND (assigned_via = ANY (ARRAY['auto'::text, 'admin'::text])));

-- index: idx_crm_leads_auto_assigned
CREATE INDEX idx_crm_leads_auto_assigned ON public.crm_leads USING btree (assigned_to, assigned_at) WHERE (assigned_via = 'auto'::text);

-- index: idx_crm_leads_closed_at
CREATE INDEX idx_crm_leads_closed_at ON public.crm_leads USING btree (closed_at) WHERE (closed_at IS NOT NULL);

-- index: idx_crm_leads_created
CREATE INDEX idx_crm_leads_created ON public.crm_leads USING btree (created_at DESC);

-- index: idx_crm_leads_follow_up
CREATE INDEX idx_crm_leads_follow_up ON public.crm_leads USING btree (next_follow_up_at) WHERE (next_follow_up_at IS NOT NULL);

-- index: idx_crm_leads_heat
CREATE INDEX idx_crm_leads_heat ON public.crm_leads USING btree (heat_score DESC);

-- index: idx_crm_leads_last_contacted
CREATE INDEX idx_crm_leads_last_contacted ON public.crm_leads USING btree (last_contacted_at DESC);

-- index: idx_crm_leads_owner_follow_up
CREATE INDEX idx_crm_leads_owner_follow_up ON public.crm_leads USING btree (assigned_to, next_follow_up_at) WHERE (status <> ALL (ARRAY['won'::public.lead_status, 'lost'::public.lead_status]));

-- index: idx_crm_leads_status
CREATE INDEX idx_crm_leads_status ON public.crm_leads USING btree (status);

-- index: idx_crm_leads_tags
CREATE INDEX idx_crm_leads_tags ON public.crm_leads USING gin (tags);

-- index: idx_dlq_retry
CREATE INDEX idx_dlq_retry ON public.dlq_tasks USING btree (next_retry_at) WHERE ((status)::text = 'pending'::text);

-- index: idx_dlq_status
CREATE INDEX idx_dlq_status ON public.dlq_tasks USING btree (status);

-- index: idx_dlq_tasks_due
CREATE INDEX idx_dlq_tasks_due ON public.dlq_tasks USING btree (status, next_retry_at);

-- index: idx_duplicate_candidates_status
CREATE INDEX idx_duplicate_candidates_status ON public.duplicate_candidates USING btree (status, created_at DESC);

-- index: idx_lead_activity_actor_time
CREATE INDEX idx_lead_activity_actor_time ON public.lead_activity USING btree (created_by, created_at);

-- index: idx_lead_activity_lead_id_created_at
CREATE INDEX idx_lead_activity_lead_id_created_at ON public.lead_activity USING btree (lead_id, created_at DESC);

-- index: idx_lead_activity_lead_type_time
CREATE INDEX idx_lead_activity_lead_type_time ON public.lead_activity USING btree (lead_id, type, created_at DESC);

-- index: idx_lead_activity_type_time
CREATE INDEX idx_lead_activity_type_time ON public.lead_activity USING btree (type, created_at);

-- index: idx_pipeline_runs_schedule
CREATE INDEX idx_pipeline_runs_schedule ON public.pipeline_runs USING btree (schedule_id, started_at DESC);

-- index: idx_pipeline_runs_started
CREATE INDEX idx_pipeline_runs_started ON public.pipeline_runs USING btree (started_at DESC);

-- index: idx_push_subscriptions_user
CREATE INDEX idx_push_subscriptions_user ON public.push_subscriptions USING btree (user_id);

-- index: idx_saved_filters_user
CREATE INDEX idx_saved_filters_user ON public.saved_filters USING btree (user_id, created_at DESC);

-- index: idx_scrape_schedules_due
CREATE INDEX idx_scrape_schedules_due ON public.scrape_schedules USING btree (next_run_at) WHERE enabled;

-- index: idx_visit_stops_lead
CREATE INDEX idx_visit_stops_lead ON public.visit_stops USING btree (lead_id);

-- index: idx_visit_stops_user_day
CREATE INDEX idx_visit_stops_user_day ON public.visit_stops USING btree (user_id, plan_date, "position");

-- index: uq_scrape_schedules_same
CREATE UNIQUE INDEX uq_scrape_schedules_same ON public.scrape_schedules USING btree (lower(btrim(city)), niche, run_at, days);

-- ==== Triggers ====

-- trigger: crm_leads crm_leads_updated_at
CREATE TRIGGER crm_leads_updated_at BEFORE UPDATE ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

-- trigger: audit_log trg_audit_log_immutable
CREATE TRIGGER trg_audit_log_immutable BEFORE DELETE OR UPDATE ON public.audit_log FOR EACH ROW EXECUTE FUNCTION public._audit_log_immutable();

-- trigger: cleaned_shops trg_cleaned_shops_keep_first_seen
CREATE TRIGGER trg_cleaned_shops_keep_first_seen BEFORE UPDATE ON public.cleaned_shops FOR EACH ROW EXECUTE FUNCTION public._cleaned_shops_keep_first_seen();

-- trigger: crm_leads trg_crm_leads_assignment
CREATE TRIGGER trg_crm_leads_assignment BEFORE INSERT OR UPDATE OF assigned_to ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public.crm_leads_assignment();

-- trigger: crm_leads trg_crm_leads_delete_audit
CREATE TRIGGER trg_crm_leads_delete_audit AFTER DELETE ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public._crm_leads_delete_audit();

-- trigger: crm_leads trg_crm_leads_dnc_on_refusal
CREATE TRIGGER trg_crm_leads_dnc_on_refusal BEFORE INSERT OR UPDATE OF lost_reason ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public._crm_leads_dnc_on_refusal();

-- trigger: crm_leads trg_crm_leads_reopened
CREATE TRIGGER trg_crm_leads_reopened BEFORE UPDATE OF status ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public._crm_leads_reopened();

-- trigger: crm_leads trg_crm_leads_stage_fields
CREATE TRIGGER trg_crm_leads_stage_fields BEFORE INSERT OR UPDATE OF status, next_follow_up_at, lost_reason ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public.crm_leads_stage_fields();

-- trigger: dnc_registry trg_dnc_audit
CREATE TRIGGER trg_dnc_audit AFTER INSERT OR DELETE ON public.dnc_registry FOR EACH ROW EXECUTE FUNCTION public._dnc_audit();

-- trigger: crm_leads trg_log_lead_assignment
CREATE TRIGGER trg_log_lead_assignment AFTER INSERT OR UPDATE OF assigned_to ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public.log_lead_assignment();

-- trigger: crm_leads trg_log_lead_status_change
CREATE TRIGGER trg_log_lead_status_change AFTER UPDATE OF status ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public.log_lead_status_change();

-- trigger: profiles trg_profiles_audit
CREATE TRIGGER trg_profiles_audit AFTER INSERT OR UPDATE OF role, active ON public.profiles FOR EACH ROW EXECUTE FUNCTION public._profiles_audit();

-- trigger: scrape_schedules trg_scrape_schedules_before
CREATE TRIGGER trg_scrape_schedules_before BEFORE INSERT OR UPDATE ON public.scrape_schedules FOR EACH ROW EXECUTE FUNCTION public._scrape_schedules_before();

-- ==== Foreign keys ====

-- fk constraint: cleaned_shops cleaned_shops_first_seen_by_fkey
ALTER TABLE ONLY public.cleaned_shops
    ADD CONSTRAINT cleaned_shops_first_seen_by_fkey FOREIGN KEY (first_seen_by) REFERENCES public.profiles(id) ON DELETE SET NULL;

-- fk constraint: cleaned_shops cleaned_shops_raw_scrape_id_fkey
ALTER TABLE ONLY public.cleaned_shops
    ADD CONSTRAINT cleaned_shops_raw_scrape_id_fkey FOREIGN KEY (raw_scrape_id) REFERENCES public.raw_scrapes(id) ON DELETE SET NULL;

-- fk constraint: crm_leads crm_leads_assigned_to_fkey
ALTER TABLE ONLY public.crm_leads
    ADD CONSTRAINT crm_leads_assigned_to_fkey FOREIGN KEY (assigned_to) REFERENCES auth.users(id);

-- fk constraint: crm_leads crm_leads_place_id_fkey
ALTER TABLE ONLY public.crm_leads
    ADD CONSTRAINT crm_leads_place_id_fkey FOREIGN KEY (place_id) REFERENCES public.cleaned_shops(place_id) ON DELETE CASCADE;

-- fk constraint: dnc_registry dnc_registry_blocked_by_fkey
ALTER TABLE ONLY public.dnc_registry
    ADD CONSTRAINT dnc_registry_blocked_by_fkey FOREIGN KEY (blocked_by) REFERENCES auth.users(id);

-- fk constraint: duplicate_candidates duplicate_candidates_reviewed_by_fkey
ALTER TABLE ONLY public.duplicate_candidates
    ADD CONSTRAINT duplicate_candidates_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES auth.users(id);

-- fk constraint: lead_activity lead_activity_created_by_fkey
ALTER TABLE ONLY public.lead_activity
    ADD CONSTRAINT lead_activity_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;

-- fk constraint: lead_activity lead_activity_lead_id_fkey
ALTER TABLE ONLY public.lead_activity
    ADD CONSTRAINT lead_activity_lead_id_fkey FOREIGN KEY (lead_id) REFERENCES public.crm_leads(id) ON DELETE CASCADE;

-- fk constraint: pipeline_runs pipeline_runs_created_by_fkey
ALTER TABLE ONLY public.pipeline_runs
    ADD CONSTRAINT pipeline_runs_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);

-- fk constraint: pipeline_runs pipeline_runs_schedule_id_fkey
ALTER TABLE ONLY public.pipeline_runs
    ADD CONSTRAINT pipeline_runs_schedule_id_fkey FOREIGN KEY (schedule_id) REFERENCES public.scrape_schedules(id) ON DELETE SET NULL;

-- fk constraint: profiles profiles_id_fkey
ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;

-- fk constraint: profiles profiles_invited_by_fkey
ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_invited_by_fkey FOREIGN KEY (invited_by) REFERENCES auth.users(id) ON DELETE SET NULL;

-- fk constraint: push_subscriptions push_subscriptions_user_id_fkey
ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT push_subscriptions_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

-- fk constraint: raw_scrapes raw_scrapes_created_by_fkey
ALTER TABLE ONLY public.raw_scrapes
    ADD CONSTRAINT raw_scrapes_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);

-- fk constraint: reminder_log reminder_log_user_id_fkey
ALTER TABLE ONLY public.reminder_log
    ADD CONSTRAINT reminder_log_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

-- fk constraint: saved_filters saved_filters_user_id_fkey
ALTER TABLE ONLY public.saved_filters
    ADD CONSTRAINT saved_filters_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

-- fk constraint: scrape_schedules scrape_schedules_created_by_fkey
ALTER TABLE ONLY public.scrape_schedules
    ADD CONSTRAINT scrape_schedules_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.profiles(id) ON DELETE SET NULL;

-- fk constraint: scrape_schedules scrape_schedules_last_run_id_fkey
ALTER TABLE ONLY public.scrape_schedules
    ADD CONSTRAINT scrape_schedules_last_run_id_fkey FOREIGN KEY (last_run_id) REFERENCES public.pipeline_runs(id) ON DELETE SET NULL;

-- fk constraint: team_settings team_settings_updated_by_fkey
ALTER TABLE ONLY public.team_settings
    ADD CONSTRAINT team_settings_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.profiles(id) ON DELETE SET NULL;

-- fk constraint: visit_stops visit_stops_lead_id_fkey
ALTER TABLE ONLY public.visit_stops
    ADD CONSTRAINT visit_stops_lead_id_fkey FOREIGN KEY (lead_id) REFERENCES public.crm_leads(id) ON DELETE CASCADE;

-- fk constraint: visit_stops visit_stops_user_id_fkey
ALTER TABLE ONLY public.visit_stops
    ADD CONSTRAINT visit_stops_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

-- ==== Row level security ====

-- policy: lead_activity activity_insert_visible_leads
CREATE POLICY activity_insert_visible_leads ON public.lead_activity FOR INSERT TO authenticated WITH CHECK (((created_by = ( SELECT auth.uid() AS uid)) AND (type = 'note'::text) AND (( SELECT public.is_admin() AS is_admin) OR (( SELECT public.is_member() AS is_member) AND (EXISTS ( SELECT 1
   FROM public.crm_leads l
  WHERE ((l.id = lead_activity.lead_id) AND ((l.assigned_to = ( SELECT auth.uid() AS uid)) OR (l.assigned_to IS NULL)))))))));

-- policy: lead_activity activity_select_visible_leads
CREATE POLICY activity_select_visible_leads ON public.lead_activity FOR SELECT TO authenticated USING ((( SELECT public.is_admin() AS is_admin) OR (( SELECT public.is_member() AS is_member) AND (EXISTS ( SELECT 1
   FROM public.crm_leads l
  WHERE ((l.id = lead_activity.lead_id) AND ((l.assigned_to = ( SELECT auth.uid() AS uid)) OR (l.assigned_to IS NULL))))))));

-- policy: city_areas admin_all_city_areas
CREATE POLICY admin_all_city_areas ON public.city_areas TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

-- policy: cleaned_shops admin_full_access_cleaned_shops
CREATE POLICY admin_full_access_cleaned_shops ON public.cleaned_shops TO authenticated USING (( SELECT public.is_admin() AS is_admin)) WITH CHECK (( SELECT public.is_admin() AS is_admin));

-- policy: crm_leads admin_full_access_crm_leads
CREATE POLICY admin_full_access_crm_leads ON public.crm_leads TO authenticated USING (( SELECT public.is_admin() AS is_admin)) WITH CHECK (( SELECT public.is_admin() AS is_admin));

-- policy: dlq_tasks admin_full_access_dlq
CREATE POLICY admin_full_access_dlq ON public.dlq_tasks TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

-- policy: pipeline_runs admin_full_access_pipeline_runs
CREATE POLICY admin_full_access_pipeline_runs ON public.pipeline_runs TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

-- policy: raw_scrapes admin_full_access_raw_scrapes
CREATE POLICY admin_full_access_raw_scrapes ON public.raw_scrapes TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

-- policy: daily_api_usage admin_manage_api_usage
CREATE POLICY admin_manage_api_usage ON public.daily_api_usage TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

-- policy: duplicate_candidates admin_select_duplicate_candidates
CREATE POLICY admin_select_duplicate_candidates ON public.duplicate_candidates FOR SELECT TO authenticated USING (public.is_admin());

-- policy: scrape_cursors admin_select_scrape_cursors
CREATE POLICY admin_select_scrape_cursors ON public.scrape_cursors FOR SELECT TO authenticated USING (public.is_admin());

-- row security: audit_log
ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;

-- policy: audit_log audit_log_admin_read
CREATE POLICY audit_log_admin_read ON public.audit_log FOR SELECT TO authenticated USING (( SELECT public.is_admin() AS is_admin));

-- policy: daily_api_usage authenticated_select_api_usage
CREATE POLICY authenticated_select_api_usage ON public.daily_api_usage FOR SELECT TO authenticated USING (( SELECT public.is_member() AS is_member));

-- policy: dnc_registry authenticated_select_dnc
CREATE POLICY authenticated_select_dnc ON public.dnc_registry FOR SELECT TO authenticated USING (( SELECT public.is_member() AS is_member));

-- policy: pipeline_runs authenticated_select_pipeline_runs
CREATE POLICY authenticated_select_pipeline_runs ON public.pipeline_runs FOR SELECT TO authenticated USING (( SELECT public.is_member() AS is_member));

-- row security: city_areas
ALTER TABLE public.city_areas ENABLE ROW LEVEL SECURITY;

-- row security: cleaned_shops
ALTER TABLE public.cleaned_shops ENABLE ROW LEVEL SECURITY;

-- row security: crm_leads
ALTER TABLE public.crm_leads ENABLE ROW LEVEL SECURITY;

-- row security: daily_api_usage
ALTER TABLE public.daily_api_usage ENABLE ROW LEVEL SECURITY;

-- row security: dlq_tasks
ALTER TABLE public.dlq_tasks ENABLE ROW LEVEL SECURITY;

-- row security: dnc_registry
ALTER TABLE public.dnc_registry ENABLE ROW LEVEL SECURITY;

-- row security: duplicate_candidates
ALTER TABLE public.duplicate_candidates ENABLE ROW LEVEL SECURITY;

-- row security: lead_activity
ALTER TABLE public.lead_activity ENABLE ROW LEVEL SECURITY;

-- policy: push_subscriptions own_delete_push_subscriptions
CREATE POLICY own_delete_push_subscriptions ON public.push_subscriptions FOR DELETE TO authenticated USING ((user_id = auth.uid()));

-- policy: push_subscriptions own_select_push_subscriptions
CREATE POLICY own_select_push_subscriptions ON public.push_subscriptions FOR SELECT TO authenticated USING ((user_id = auth.uid()));

-- row security: pipeline_runs
ALTER TABLE public.pipeline_runs ENABLE ROW LEVEL SECURITY;

-- row security: profiles
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

-- policy: profiles profiles_select_members
CREATE POLICY profiles_select_members ON public.profiles FOR SELECT TO authenticated USING (((id = ( SELECT auth.uid() AS uid)) OR ( SELECT public.is_member() AS is_member)));

-- row security: push_subscriptions
ALTER TABLE public.push_subscriptions ENABLE ROW LEVEL SECURITY;

-- row security: raw_scrapes
ALTER TABLE public.raw_scrapes ENABLE ROW LEVEL SECURITY;

-- row security: reminder_log
ALTER TABLE public.reminder_log ENABLE ROW LEVEL SECURITY;

-- policy: dnc_registry sales_insert_dnc
CREATE POLICY sales_insert_dnc ON public.dnc_registry FOR INSERT TO authenticated WITH CHECK (( SELECT public.is_member() AS is_member));

-- policy: crm_leads sales_select_assigned_leads
CREATE POLICY sales_select_assigned_leads ON public.crm_leads FOR SELECT TO authenticated USING ((( SELECT public.is_member() AS is_member) AND ((assigned_to = ( SELECT auth.uid() AS uid)) OR (assigned_to IS NULL))));

-- policy: cleaned_shops sales_select_cleaned_shops
CREATE POLICY sales_select_cleaned_shops ON public.cleaned_shops FOR SELECT TO authenticated USING ((( SELECT public.is_member() AS is_member) AND (EXISTS ( SELECT 1
   FROM public.crm_leads l
  WHERE (((l.place_id)::text = (cleaned_shops.place_id)::text) AND ((l.assigned_to = ( SELECT auth.uid() AS uid)) OR (l.assigned_to IS NULL)))))));

-- policy: crm_leads sales_update_assigned_leads
CREATE POLICY sales_update_assigned_leads ON public.crm_leads FOR UPDATE TO authenticated USING ((( SELECT public.is_member() AS is_member) AND ((assigned_to = ( SELECT auth.uid() AS uid)) OR (assigned_to IS NULL)))) WITH CHECK ((( SELECT public.is_member() AS is_member) AND (assigned_to = ( SELECT auth.uid() AS uid))));

-- row security: saved_filters
ALTER TABLE public.saved_filters ENABLE ROW LEVEL SECURITY;

-- policy: saved_filters saved_filters_delete_own
CREATE POLICY saved_filters_delete_own ON public.saved_filters FOR DELETE TO authenticated USING ((user_id = auth.uid()));

-- policy: saved_filters saved_filters_insert_own
CREATE POLICY saved_filters_insert_own ON public.saved_filters FOR INSERT TO authenticated WITH CHECK (((user_id = ( SELECT auth.uid() AS uid)) AND ( SELECT public.is_member() AS is_member)));

-- policy: saved_filters saved_filters_select_own
CREATE POLICY saved_filters_select_own ON public.saved_filters FOR SELECT TO authenticated USING (((user_id = ( SELECT auth.uid() AS uid)) AND ( SELECT public.is_member() AS is_member)));

-- row security: scrape_cursors
ALTER TABLE public.scrape_cursors ENABLE ROW LEVEL SECURITY;

-- row security: scrape_schedules
ALTER TABLE public.scrape_schedules ENABLE ROW LEVEL SECURITY;

-- policy: scrape_schedules scrape_schedules_admin
CREATE POLICY scrape_schedules_admin ON public.scrape_schedules TO authenticated USING (( SELECT public.is_admin() AS is_admin)) WITH CHECK (( SELECT public.is_admin() AS is_admin));

-- row security: team_settings
ALTER TABLE public.team_settings ENABLE ROW LEVEL SECURITY;

-- policy: team_settings team_settings_select
CREATE POLICY team_settings_select ON public.team_settings FOR SELECT TO authenticated USING (( SELECT public.is_member() AS is_member));

-- row security: visit_stops
ALTER TABLE public.visit_stops ENABLE ROW LEVEL SECURITY;

-- policy: visit_stops visit_stops_delete_own
CREATE POLICY visit_stops_delete_own ON public.visit_stops FOR DELETE TO authenticated USING ((( SELECT public.is_member() AS is_member) AND (user_id = ( SELECT auth.uid() AS uid))));

-- policy: visit_stops visit_stops_select
CREATE POLICY visit_stops_select ON public.visit_stops FOR SELECT TO authenticated USING (((( SELECT public.is_member() AS is_member) AND (user_id = ( SELECT auth.uid() AS uid))) OR ( SELECT public.is_admin() AS is_admin)));

-- ==== Grants ====

-- SCHEMA public
GRANT USAGE ON SCHEMA public TO postgres;
GRANT USAGE ON SCHEMA public TO anon;
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT USAGE ON SCHEMA public TO service_role;

-- FUNCTION _actor()
REVOKE ALL ON FUNCTION public._actor() FROM PUBLIC;
GRANT ALL ON FUNCTION public._actor() TO authenticated;
GRANT ALL ON FUNCTION public._actor() TO service_role;

-- FUNCTION _assert_admin(p_actor uuid)
REVOKE ALL ON FUNCTION public._assert_admin(p_actor uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public._assert_admin(p_actor uuid) TO service_role;

-- FUNCTION _audit(p_action text, p_entity text, p_entity_id text, p_details jsonb)
REVOKE ALL ON FUNCTION public._audit(p_action text, p_entity text, p_entity_id text, p_details jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public._audit(p_action text, p_entity text, p_entity_id text, p_details jsonb) TO service_role;

-- FUNCTION _audit_log_immutable()
REVOKE ALL ON FUNCTION public._audit_log_immutable() FROM PUBLIC;
GRANT ALL ON FUNCTION public._audit_log_immutable() TO service_role;

-- FUNCTION _can_work_lead(p_assigned_to uuid)
REVOKE ALL ON FUNCTION public._can_work_lead(p_assigned_to uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public._can_work_lead(p_assigned_to uuid) TO authenticated;
GRANT ALL ON FUNCTION public._can_work_lead(p_assigned_to uuid) TO service_role;

-- FUNCTION _cleaned_shops_keep_first_seen()
REVOKE ALL ON FUNCTION public._cleaned_shops_keep_first_seen() FROM PUBLIC;
GRANT ALL ON FUNCTION public._cleaned_shops_keep_first_seen() TO service_role;

-- FUNCTION _crm_leads_delete_audit()
REVOKE ALL ON FUNCTION public._crm_leads_delete_audit() FROM PUBLIC;
GRANT ALL ON FUNCTION public._crm_leads_delete_audit() TO service_role;

-- FUNCTION _crm_leads_dnc_on_refusal()
REVOKE ALL ON FUNCTION public._crm_leads_dnc_on_refusal() FROM PUBLIC;
GRANT ALL ON FUNCTION public._crm_leads_dnc_on_refusal() TO service_role;

-- FUNCTION _crm_leads_reopened()
REVOKE ALL ON FUNCTION public._crm_leads_reopened() FROM PUBLIC;
GRANT ALL ON FUNCTION public._crm_leads_reopened() TO service_role;

-- FUNCTION _distance_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)
REVOKE ALL ON FUNCTION public._distance_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision) FROM PUBLIC;
GRANT ALL ON FUNCTION public._distance_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision) TO authenticated;
GRANT ALL ON FUNCTION public._distance_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision) TO service_role;

-- FUNCTION _dnc_audit()
REVOKE ALL ON FUNCTION public._dnc_audit() FROM PUBLIC;
GRANT ALL ON FUNCTION public._dnc_audit() TO service_role;

-- FUNCTION _dnc_from_place(p_place text, p_lead uuid, p_reason text)
REVOKE ALL ON FUNCTION public._dnc_from_place(p_place text, p_lead uuid, p_reason text) FROM PUBLIC;
GRANT ALL ON FUNCTION public._dnc_from_place(p_place text, p_lead uuid, p_reason text) TO service_role;

-- TABLE crm_leads
GRANT ALL ON TABLE public.crm_leads TO anon;
GRANT ALL ON TABLE public.crm_leads TO authenticated;
GRANT ALL ON TABLE public.crm_leads TO service_role;

-- FUNCTION _filtered_leads(p jsonb, p_use_status boolean)
REVOKE ALL ON FUNCTION public._filtered_leads(p jsonb, p_use_status boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public._filtered_leads(p jsonb, p_use_status boolean) TO authenticated;
GRANT ALL ON FUNCTION public._filtered_leads(p jsonb, p_use_status boolean) TO service_role;

-- FUNCTION _generic_hosts()
REVOKE ALL ON FUNCTION public._generic_hosts() FROM PUBLIC;
GRANT ALL ON FUNCTION public._generic_hosts() TO authenticated;
GRANT ALL ON FUNCTION public._generic_hosts() TO service_role;

-- FUNCTION _is_positive_outcome(p_meta jsonb)
REVOKE ALL ON FUNCTION public._is_positive_outcome(p_meta jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public._is_positive_outcome(p_meta jsonb) TO authenticated;
GRANT ALL ON FUNCTION public._is_positive_outcome(p_meta jsonb) TO service_role;

-- FUNCTION _ist_bucket(p_at timestamp with time zone, p_unit text)
REVOKE ALL ON FUNCTION public._ist_bucket(p_at timestamp with time zone, p_unit text) FROM PUBLIC;
GRANT ALL ON FUNCTION public._ist_bucket(p_at timestamp with time zone, p_unit text) TO authenticated;
GRANT ALL ON FUNCTION public._ist_bucket(p_at timestamp with time zone, p_unit text) TO service_role;

-- FUNCTION _ist_today()
REVOKE ALL ON FUNCTION public._ist_today() FROM PUBLIC;
GRANT ALL ON FUNCTION public._ist_today() TO authenticated;
GRANT ALL ON FUNCTION public._ist_today() TO service_role;

-- FUNCTION _lead_card(l public.crm_leads)
REVOKE ALL ON FUNCTION public._lead_card(l public.crm_leads) FROM PUBLIC;
GRANT ALL ON FUNCTION public._lead_card(l public.crm_leads) TO authenticated;
GRANT ALL ON FUNCTION public._lead_card(l public.crm_leads) TO service_role;

-- FUNCTION _next_schedule_run(p_days smallint[], p_time time without time zone, p_after timestamp with time zone)
REVOKE ALL ON FUNCTION public._next_schedule_run(p_days smallint[], p_time time without time zone, p_after timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public._next_schedule_run(p_days smallint[], p_time time without time zone, p_after timestamp with time zone) TO authenticated;
GRANT ALL ON FUNCTION public._next_schedule_run(p_days smallint[], p_time time without time zone, p_after timestamp with time zone) TO service_role;

-- FUNCTION _norm_domain(p text)
REVOKE ALL ON FUNCTION public._norm_domain(p text) FROM PUBLIC;
GRANT ALL ON FUNCTION public._norm_domain(p text) TO authenticated;
GRANT ALL ON FUNCTION public._norm_domain(p text) TO service_role;

-- FUNCTION _norm_phone(p text)
REVOKE ALL ON FUNCTION public._norm_phone(p text) FROM PUBLIC;
GRANT ALL ON FUNCTION public._norm_phone(p text) TO authenticated;
GRANT ALL ON FUNCTION public._norm_phone(p text) TO service_role;

-- FUNCTION _normalize_cities(p_cities text[])
REVOKE ALL ON FUNCTION public._normalize_cities(p_cities text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public._normalize_cities(p_cities text[]) TO authenticated;
GRANT ALL ON FUNCTION public._normalize_cities(p_cities text[]) TO service_role;

-- FUNCTION _pick_auto_rep(p_city text)
REVOKE ALL ON FUNCTION public._pick_auto_rep(p_city text) FROM PUBLIC;
GRANT ALL ON FUNCTION public._pick_auto_rep(p_city text) TO service_role;

-- FUNCTION _place_dnc(p_place text)
REVOKE ALL ON FUNCTION public._place_dnc(p_place text) FROM PUBLIC;
GRANT ALL ON FUNCTION public._place_dnc(p_place text) TO authenticated;
GRANT ALL ON FUNCTION public._place_dnc(p_place text) TO service_role;

-- FUNCTION _plan_date(p_date date)
REVOKE ALL ON FUNCTION public._plan_date(p_date date) FROM PUBLIC;
GRANT ALL ON FUNCTION public._plan_date(p_date date) TO authenticated;
GRANT ALL ON FUNCTION public._plan_date(p_date date) TO service_role;

-- FUNCTION _profiles_audit()
REVOKE ALL ON FUNCTION public._profiles_audit() FROM PUBLIC;
GRANT ALL ON FUNCTION public._profiles_audit() TO service_role;

-- FUNCTION _recent_attempts(p_lead uuid)
REVOKE ALL ON FUNCTION public._recent_attempts(p_lead uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public._recent_attempts(p_lead uuid) TO authenticated;
GRANT ALL ON FUNCTION public._recent_attempts(p_lead uuid) TO service_role;

-- FUNCTION _sales_breakdown(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone, p_dim text)
REVOKE ALL ON FUNCTION public._sales_breakdown(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone, p_dim text) FROM PUBLIC;
GRANT ALL ON FUNCTION public._sales_breakdown(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone, p_dim text) TO service_role;

-- FUNCTION _sales_kpis(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone)
REVOKE ALL ON FUNCTION public._sales_kpis(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public._sales_kpis(p_owner uuid, p_t0 timestamp with time zone, p_t1 timestamp with time zone) TO service_role;

-- FUNCTION _scrape_schedules_before()
REVOKE ALL ON FUNCTION public._scrape_schedules_before() FROM PUBLIC;
GRANT ALL ON FUNCTION public._scrape_schedules_before() TO service_role;

-- FUNCTION assign_leads(p_leads uuid[], p_to uuid)
REVOKE ALL ON FUNCTION public.assign_leads(p_leads uuid[], p_to uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.assign_leads(p_leads uuid[], p_to uuid) TO authenticated;
GRANT ALL ON FUNCTION public.assign_leads(p_leads uuid[], p_to uuid) TO service_role;

-- FUNCTION auto_assign_pool(p_limit integer)
REVOKE ALL ON FUNCTION public.auto_assign_pool(p_limit integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.auto_assign_pool(p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION public.auto_assign_pool(p_limit integer) TO service_role;

-- FUNCTION check_in_visit(p_lead uuid, p_lat double precision, p_lng double precision, p_accuracy_m double precision)
REVOKE ALL ON FUNCTION public.check_in_visit(p_lead uuid, p_lat double precision, p_lng double precision, p_accuracy_m double precision) FROM PUBLIC;
GRANT ALL ON FUNCTION public.check_in_visit(p_lead uuid, p_lat double precision, p_lng double precision, p_accuracy_m double precision) TO authenticated;
GRANT ALL ON FUNCTION public.check_in_visit(p_lead uuid, p_lat double precision, p_lng double precision, p_accuracy_m double precision) TO service_role;

-- FUNCTION claim_daily_digests(p_now timestamp with time zone)
REVOKE ALL ON FUNCTION public.claim_daily_digests(p_now timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.claim_daily_digests(p_now timestamp with time zone) TO service_role;

-- TABLE dlq_tasks
GRANT ALL ON TABLE public.dlq_tasks TO anon;
GRANT ALL ON TABLE public.dlq_tasks TO authenticated;
GRANT ALL ON TABLE public.dlq_tasks TO service_role;

-- FUNCTION claim_dlq_tasks(p_limit integer, p_lease interval)
REVOKE ALL ON FUNCTION public.claim_dlq_tasks(p_limit integer, p_lease interval) FROM PUBLIC;
GRANT ALL ON FUNCTION public.claim_dlq_tasks(p_limit integer, p_lease interval) TO service_role;

-- FUNCTION claim_due_reminders(p_now timestamp with time zone)
REVOKE ALL ON FUNCTION public.claim_due_reminders(p_now timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.claim_due_reminders(p_now timestamp with time zone) TO service_role;

-- FUNCTION claim_due_schedules(p_limit integer)
REVOKE ALL ON FUNCTION public.claim_due_schedules(p_limit integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.claim_due_schedules(p_limit integer) TO service_role;

-- FUNCTION claim_lead(p_lead uuid)
REVOKE ALL ON FUNCTION public.claim_lead(p_lead uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.claim_lead(p_lead uuid) TO authenticated;
GRANT ALL ON FUNCTION public.claim_lead(p_lead uuid) TO service_role;

-- FUNCTION claim_new_assignments(p_now timestamp with time zone)
REVOKE ALL ON FUNCTION public.claim_new_assignments(p_now timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.claim_new_assignments(p_now timestamp with time zone) TO service_role;

-- FUNCTION classify_scrape_candidates(p jsonb, p_similarity real, p_distance_m real)
REVOKE ALL ON FUNCTION public.classify_scrape_candidates(p jsonb, p_similarity real, p_distance_m real) FROM PUBLIC;
GRANT ALL ON FUNCTION public.classify_scrape_candidates(p jsonb, p_similarity real, p_distance_m real) TO service_role;

-- FUNCTION crm_leads_assignment()
REVOKE ALL ON FUNCTION public.crm_leads_assignment() FROM PUBLIC;
GRANT ALL ON FUNCTION public.crm_leads_assignment() TO service_role;

-- FUNCTION crm_leads_stage_fields()
GRANT ALL ON FUNCTION public.crm_leads_stage_fields() TO anon;
GRANT ALL ON FUNCTION public.crm_leads_stage_fields() TO authenticated;
GRANT ALL ON FUNCTION public.crm_leads_stage_fields() TO service_role;

-- FUNCTION delete_push_subscription(p_endpoint text)
REVOKE ALL ON FUNCTION public.delete_push_subscription(p_endpoint text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.delete_push_subscription(p_endpoint text) TO authenticated;
GRANT ALL ON FUNCTION public.delete_push_subscription(p_endpoint text) TO service_role;

-- FUNCTION dlq_fail_retry(p_task uuid, p_error text)
REVOKE ALL ON FUNCTION public.dlq_fail_retry(p_task uuid, p_error text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.dlq_fail_retry(p_task uuid, p_error text) TO service_role;

-- FUNCTION dnc_add(p_phone text, p_website text, p_shop_name text, p_reason text)
REVOKE ALL ON FUNCTION public.dnc_add(p_phone text, p_website text, p_shop_name text, p_reason text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.dnc_add(p_phone text, p_website text, p_shop_name text, p_reason text) TO authenticated;
GRANT ALL ON FUNCTION public.dnc_add(p_phone text, p_website text, p_shop_name text, p_reason text) TO service_role;

-- FUNCTION dnc_list(p_search text, p_limit integer, p_offset integer)
REVOKE ALL ON FUNCTION public.dnc_list(p_search text, p_limit integer, p_offset integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.dnc_list(p_search text, p_limit integer, p_offset integer) TO authenticated;
GRANT ALL ON FUNCTION public.dnc_list(p_search text, p_limit integer, p_offset integer) TO service_role;

-- FUNCTION dnc_remove(p_id uuid, p_reason text)
REVOKE ALL ON FUNCTION public.dnc_remove(p_id uuid, p_reason text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.dnc_remove(p_id uuid, p_reason text) TO authenticated;
GRANT ALL ON FUNCTION public.dnc_remove(p_id uuid, p_reason text) TO service_role;

-- FUNCTION export_leads(p jsonb, p_limit integer)
REVOKE ALL ON FUNCTION public.export_leads(p jsonb, p_limit integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.export_leads(p jsonb, p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION public.export_leads(p jsonb, p_limit integer) TO service_role;

-- FUNCTION forget_business(p_lead uuid, p_reason text)
REVOKE ALL ON FUNCTION public.forget_business(p_lead uuid, p_reason text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.forget_business(p_lead uuid, p_reason text) TO authenticated;
GRANT ALL ON FUNCTION public.forget_business(p_lead uuid, p_reason text) TO service_role;

-- FUNCTION gemini_quota_available(max_calls integer)
REVOKE ALL ON FUNCTION public.gemini_quota_available(max_calls integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.gemini_quota_available(max_calls integer) TO authenticated;
GRANT ALL ON FUNCTION public.gemini_quota_available(max_calls integer) TO service_role;

-- FUNCTION increment_gemini_calls(max_calls integer)
REVOKE ALL ON FUNCTION public.increment_gemini_calls(max_calls integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.increment_gemini_calls(max_calls integer) TO authenticated;
GRANT ALL ON FUNCTION public.increment_gemini_calls(max_calls integer) TO service_role;

-- FUNCTION increment_scraper_runs(max_runs integer)
REVOKE ALL ON FUNCTION public.increment_scraper_runs(max_runs integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.increment_scraper_runs(max_runs integer) TO service_role;

-- FUNCTION is_admin()
GRANT ALL ON FUNCTION public.is_admin() TO anon;
GRANT ALL ON FUNCTION public.is_admin() TO authenticated;
GRANT ALL ON FUNCTION public.is_admin() TO service_role;

-- FUNCTION is_member()
REVOKE ALL ON FUNCTION public.is_member() FROM PUBLIC;
GRANT ALL ON FUNCTION public.is_member() TO authenticated;
GRANT ALL ON FUNCTION public.is_member() TO service_role;

-- FUNCTION lead_compliance(p_lead uuid)
REVOKE ALL ON FUNCTION public.lead_compliance(p_lead uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.lead_compliance(p_lead uuid) TO authenticated;
GRANT ALL ON FUNCTION public.lead_compliance(p_lead uuid) TO service_role;

-- FUNCTION lead_counts(p jsonb)
REVOKE ALL ON FUNCTION public.lead_counts(p jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.lead_counts(p jsonb) TO authenticated;
GRANT ALL ON FUNCTION public.lead_counts(p jsonb) TO service_role;

-- FUNCTION lead_filter_options()
REVOKE ALL ON FUNCTION public.lead_filter_options() FROM PUBLIC;
GRANT ALL ON FUNCTION public.lead_filter_options() TO authenticated;
GRANT ALL ON FUNCTION public.lead_filter_options() TO service_role;

-- FUNCTION list_team()
REVOKE ALL ON FUNCTION public.list_team() FROM PUBLIC;
GRANT ALL ON FUNCTION public.list_team() TO authenticated;
GRANT ALL ON FUNCTION public.list_team() TO service_role;

-- FUNCTION log_lead_assignment()
REVOKE ALL ON FUNCTION public.log_lead_assignment() FROM PUBLIC;
GRANT ALL ON FUNCTION public.log_lead_assignment() TO service_role;

-- FUNCTION log_lead_outcome(p_lead uuid, p_channel text, p_outcome text, p_note text, p_next_follow_up timestamp with time zone, p_status public.lead_status, p_lost_reason text, p_lost_note text, p_deal_value numeric)
REVOKE ALL ON FUNCTION public.log_lead_outcome(p_lead uuid, p_channel text, p_outcome text, p_note text, p_next_follow_up timestamp with time zone, p_status public.lead_status, p_lost_reason text, p_lost_note text, p_deal_value numeric) FROM PUBLIC;
GRANT ALL ON FUNCTION public.log_lead_outcome(p_lead uuid, p_channel text, p_outcome text, p_note text, p_next_follow_up timestamp with time zone, p_status public.lead_status, p_lost_reason text, p_lost_note text, p_deal_value numeric) TO authenticated;
GRANT ALL ON FUNCTION public.log_lead_outcome(p_lead uuid, p_channel text, p_outcome text, p_note text, p_next_follow_up timestamp with time zone, p_status public.lead_status, p_lost_reason text, p_lost_note text, p_deal_value numeric) TO service_role;

-- FUNCTION log_lead_status_change()
GRANT ALL ON FUNCTION public.log_lead_status_change() TO anon;
GRANT ALL ON FUNCTION public.log_lead_status_change() TO authenticated;
GRANT ALL ON FUNCTION public.log_lead_status_change() TO service_role;

-- FUNCTION map_leads(p_filters jsonb, p_include_closed boolean, p_limit integer)
REVOKE ALL ON FUNCTION public.map_leads(p_filters jsonb, p_include_closed boolean, p_limit integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.map_leads(p_filters jsonb, p_include_closed boolean, p_limit integer) TO authenticated;
GRANT ALL ON FUNCTION public.map_leads(p_filters jsonb, p_include_closed boolean, p_limit integer) TO service_role;

-- FUNCTION member_deactivate(p_actor uuid, p_user uuid, p_reassign_to uuid)
REVOKE ALL ON FUNCTION public.member_deactivate(p_actor uuid, p_user uuid, p_reassign_to uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.member_deactivate(p_actor uuid, p_user uuid, p_reassign_to uuid) TO service_role;

-- FUNCTION member_reactivate(p_actor uuid, p_user uuid)
REVOKE ALL ON FUNCTION public.member_reactivate(p_actor uuid, p_user uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.member_reactivate(p_actor uuid, p_user uuid) TO service_role;

-- FUNCTION member_set_role(p_actor uuid, p_user uuid, p_role text)
REVOKE ALL ON FUNCTION public.member_set_role(p_actor uuid, p_user uuid, p_role text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.member_set_role(p_actor uuid, p_user uuid, p_role text) TO service_role;

-- FUNCTION member_setup(p_actor uuid, p_user uuid, p_full_name text, p_role text, p_cities text[], p_daily_cap integer)
REVOKE ALL ON FUNCTION public.member_setup(p_actor uuid, p_user uuid, p_full_name text, p_role text, p_cities text[], p_daily_cap integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.member_setup(p_actor uuid, p_user uuid, p_full_name text, p_role text, p_cities text[], p_daily_cap integer) TO service_role;

-- FUNCTION merge_lead_tags(p_place_ids text[], p_tags text[])
REVOKE ALL ON FUNCTION public.merge_lead_tags(p_place_ids text[], p_tags text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.merge_lead_tags(p_place_ids text[], p_tags text[]) TO service_role;

-- FUNCTION plan_add(p_leads uuid[], p_date date)
REVOKE ALL ON FUNCTION public.plan_add(p_leads uuid[], p_date date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.plan_add(p_leads uuid[], p_date date) TO authenticated;
GRANT ALL ON FUNCTION public.plan_add(p_leads uuid[], p_date date) TO service_role;

-- FUNCTION plan_remove(p_lead uuid, p_date date)
REVOKE ALL ON FUNCTION public.plan_remove(p_lead uuid, p_date date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.plan_remove(p_lead uuid, p_date date) TO authenticated;
GRANT ALL ON FUNCTION public.plan_remove(p_lead uuid, p_date date) TO service_role;

-- FUNCTION plan_reorder(p_leads uuid[], p_date date)
REVOKE ALL ON FUNCTION public.plan_reorder(p_leads uuid[], p_date date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.plan_reorder(p_leads uuid[], p_date date) TO authenticated;
GRANT ALL ON FUNCTION public.plan_reorder(p_leads uuid[], p_date date) TO service_role;

-- FUNCTION refund_gemini_call()
REVOKE ALL ON FUNCTION public.refund_gemini_call() FROM PUBLIC;
GRANT ALL ON FUNCTION public.refund_gemini_call() TO service_role;

-- FUNCTION release_lead(p_lead uuid)
REVOKE ALL ON FUNCTION public.release_lead(p_lead uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.release_lead(p_lead uuid) TO authenticated;
GRANT ALL ON FUNCTION public.release_lead(p_lead uuid) TO service_role;

-- FUNCTION reserve_serpapi_search(max_month integer)
REVOKE ALL ON FUNCTION public.reserve_serpapi_search(max_month integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.reserve_serpapi_search(max_month integer) TO service_role;

-- FUNCTION run_retention(p_dry_run boolean, p_now timestamp with time zone)
REVOKE ALL ON FUNCTION public.run_retention(p_dry_run boolean, p_now timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.run_retention(p_dry_run boolean, p_now timestamp with time zone) TO service_role;

-- FUNCTION sales_stats(p_from date, p_to date, p_owner uuid)
REVOKE ALL ON FUNCTION public.sales_stats(p_from date, p_to date, p_owner uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION public.sales_stats(p_from date, p_to date, p_owner uuid) TO authenticated;
GRANT ALL ON FUNCTION public.sales_stats(p_from date, p_to date, p_owner uuid) TO service_role;

-- FUNCTION save_lead_pitch(p_lead uuid, p_text text, p_language text)
REVOKE ALL ON FUNCTION public.save_lead_pitch(p_lead uuid, p_text text, p_language text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.save_lead_pitch(p_lead uuid, p_text text, p_language text) TO authenticated;
GRANT ALL ON FUNCTION public.save_lead_pitch(p_lead uuid, p_text text, p_language text) TO service_role;

-- FUNCTION save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_user_agent text)
REVOKE ALL ON FUNCTION public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_user_agent text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_user_agent text) TO authenticated;
GRANT ALL ON FUNCTION public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_user_agent text) TO service_role;

-- FUNCTION scrape_city_suggestions()
REVOKE ALL ON FUNCTION public.scrape_city_suggestions() FROM PUBLIC;
GRANT ALL ON FUNCTION public.scrape_city_suggestions() TO authenticated;
GRANT ALL ON FUNCTION public.scrape_city_suggestions() TO service_role;

-- FUNCTION scrape_progress(p_city text, p_niche text)
REVOKE ALL ON FUNCTION public.scrape_progress(p_city text, p_niche text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.scrape_progress(p_city text, p_niche text) TO authenticated;
GRANT ALL ON FUNCTION public.scrape_progress(p_city text, p_niche text) TO service_role;

-- FUNCTION search_leads(p jsonb)
REVOKE ALL ON FUNCTION public.search_leads(p jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.search_leads(p jsonb) TO authenticated;
GRANT ALL ON FUNCTION public.search_leads(p jsonb) TO service_role;

-- FUNCTION set_contact_cap(p_cap integer, p_days integer)
REVOKE ALL ON FUNCTION public.set_contact_cap(p_cap integer, p_days integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.set_contact_cap(p_cap integer, p_days integer) TO authenticated;
GRANT ALL ON FUNCTION public.set_contact_cap(p_cap integer, p_days integer) TO service_role;

-- FUNCTION set_default_app_role()
GRANT ALL ON FUNCTION public.set_default_app_role() TO anon;
GRANT ALL ON FUNCTION public.set_default_app_role() TO authenticated;
GRANT ALL ON FUNCTION public.set_default_app_role() TO service_role;

-- FUNCTION set_leaderboard_visible(p_visible boolean)
REVOKE ALL ON FUNCTION public.set_leaderboard_visible(p_visible boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.set_leaderboard_visible(p_visible boolean) TO authenticated;
GRANT ALL ON FUNCTION public.set_leaderboard_visible(p_visible boolean) TO service_role;

-- FUNCTION snooze_lead(p_lead uuid, p_until timestamp with time zone)
REVOKE ALL ON FUNCTION public.snooze_lead(p_lead uuid, p_until timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION public.snooze_lead(p_lead uuid, p_until timestamp with time zone) TO authenticated;
GRANT ALL ON FUNCTION public.snooze_lead(p_lead uuid, p_until timestamp with time zone) TO service_role;

-- FUNCTION sync_profile_from_auth()
REVOKE ALL ON FUNCTION public.sync_profile_from_auth() FROM PUBLIC;
GRANT ALL ON FUNCTION public.sync_profile_from_auth() TO service_role;

-- FUNCTION team_leaderboard(p_from date, p_to date)
REVOKE ALL ON FUNCTION public.team_leaderboard(p_from date, p_to date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.team_leaderboard(p_from date, p_to date) TO authenticated;
GRANT ALL ON FUNCTION public.team_leaderboard(p_from date, p_to date) TO service_role;

-- FUNCTION today_queue(p jsonb)
REVOKE ALL ON FUNCTION public.today_queue(p jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.today_queue(p jsonb) TO authenticated;
GRANT ALL ON FUNCTION public.today_queue(p jsonb) TO service_role;

-- FUNCTION update_member(p_id uuid, p_cities text[], p_daily_cap integer)
REVOKE ALL ON FUNCTION public.update_member(p_id uuid, p_cities text[], p_daily_cap integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.update_member(p_id uuid, p_cities text[], p_daily_cap integer) TO authenticated;
GRANT ALL ON FUNCTION public.update_member(p_id uuid, p_cities text[], p_daily_cap integer) TO service_role;

-- FUNCTION update_updated_at_column()
GRANT ALL ON FUNCTION public.update_updated_at_column() TO anon;
GRANT ALL ON FUNCTION public.update_updated_at_column() TO authenticated;
GRANT ALL ON FUNCTION public.update_updated_at_column() TO service_role;

-- FUNCTION visit_plan(p_date date)
REVOKE ALL ON FUNCTION public.visit_plan(p_date date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.visit_plan(p_date date) TO authenticated;
GRANT ALL ON FUNCTION public.visit_plan(p_date date) TO service_role;

-- TABLE audit_log
GRANT SELECT ON TABLE public.audit_log TO authenticated;
GRANT SELECT ON TABLE public.audit_log TO service_role;

-- SEQUENCE audit_log_id_seq
GRANT ALL ON SEQUENCE public.audit_log_id_seq TO anon;
GRANT ALL ON SEQUENCE public.audit_log_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.audit_log_id_seq TO service_role;

-- TABLE city_areas
GRANT ALL ON TABLE public.city_areas TO anon;
GRANT ALL ON TABLE public.city_areas TO authenticated;
GRANT ALL ON TABLE public.city_areas TO service_role;

-- TABLE cleaned_shops
GRANT ALL ON TABLE public.cleaned_shops TO anon;
GRANT ALL ON TABLE public.cleaned_shops TO authenticated;
GRANT ALL ON TABLE public.cleaned_shops TO service_role;

-- TABLE daily_api_usage
GRANT ALL ON TABLE public.daily_api_usage TO anon;
GRANT ALL ON TABLE public.daily_api_usage TO authenticated;
GRANT ALL ON TABLE public.daily_api_usage TO service_role;

-- TABLE dnc_registry
GRANT SELECT,INSERT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.dnc_registry TO anon;
GRANT SELECT,INSERT,REFERENCES,TRIGGER,MAINTAIN ON TABLE public.dnc_registry TO authenticated;
GRANT ALL ON TABLE public.dnc_registry TO service_role;

-- TABLE duplicate_candidates
GRANT ALL ON TABLE public.duplicate_candidates TO anon;
GRANT ALL ON TABLE public.duplicate_candidates TO authenticated;
GRANT ALL ON TABLE public.duplicate_candidates TO service_role;

-- TABLE lead_activity
GRANT ALL ON TABLE public.lead_activity TO anon;
GRANT ALL ON TABLE public.lead_activity TO authenticated;
GRANT ALL ON TABLE public.lead_activity TO service_role;

-- TABLE pipeline_runs
GRANT ALL ON TABLE public.pipeline_runs TO anon;
GRANT ALL ON TABLE public.pipeline_runs TO authenticated;
GRANT ALL ON TABLE public.pipeline_runs TO service_role;

-- TABLE profiles
GRANT ALL ON TABLE public.profiles TO service_role;

-- COLUMN profiles.id
GRANT SELECT(id) ON TABLE public.profiles TO authenticated;

-- COLUMN profiles.full_name
GRANT SELECT(full_name) ON TABLE public.profiles TO authenticated;

-- COLUMN profiles.role
GRANT SELECT(role) ON TABLE public.profiles TO authenticated;

-- COLUMN profiles.active
GRANT SELECT(active) ON TABLE public.profiles TO authenticated;

-- TABLE push_subscriptions
GRANT ALL ON TABLE public.push_subscriptions TO authenticated;
GRANT ALL ON TABLE public.push_subscriptions TO service_role;

-- TABLE raw_scrapes
GRANT ALL ON TABLE public.raw_scrapes TO anon;
GRANT ALL ON TABLE public.raw_scrapes TO authenticated;
GRANT ALL ON TABLE public.raw_scrapes TO service_role;

-- TABLE reminder_log
GRANT ALL ON TABLE public.reminder_log TO service_role;

-- TABLE saved_filters
GRANT ALL ON TABLE public.saved_filters TO anon;
GRANT ALL ON TABLE public.saved_filters TO authenticated;
GRANT ALL ON TABLE public.saved_filters TO service_role;

-- TABLE scrape_cursors
GRANT ALL ON TABLE public.scrape_cursors TO anon;
GRANT ALL ON TABLE public.scrape_cursors TO authenticated;
GRANT ALL ON TABLE public.scrape_cursors TO service_role;

-- TABLE scrape_schedules
GRANT ALL ON TABLE public.scrape_schedules TO service_role;
GRANT SELECT,INSERT,DELETE ON TABLE public.scrape_schedules TO authenticated;

-- COLUMN scrape_schedules.city
GRANT UPDATE(city) ON TABLE public.scrape_schedules TO authenticated;

-- COLUMN scrape_schedules.niche
GRANT UPDATE(niche) ON TABLE public.scrape_schedules TO authenticated;

-- COLUMN scrape_schedules.target
GRANT UPDATE(target) ON TABLE public.scrape_schedules TO authenticated;

-- COLUMN scrape_schedules.days
GRANT UPDATE(days) ON TABLE public.scrape_schedules TO authenticated;

-- COLUMN scrape_schedules.run_at
GRANT UPDATE(run_at) ON TABLE public.scrape_schedules TO authenticated;

-- COLUMN scrape_schedules.enabled
GRANT UPDATE(enabled) ON TABLE public.scrape_schedules TO authenticated;

-- TABLE team_settings
GRANT ALL ON TABLE public.team_settings TO service_role;
GRANT SELECT ON TABLE public.team_settings TO authenticated;

-- TABLE visit_stops
GRANT ALL ON TABLE public.visit_stops TO service_role;
GRANT SELECT,DELETE ON TABLE public.visit_stops TO authenticated;

-- Restore Supabase's default grants for objects added by later migrations.
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon, authenticated, service_role;

-- ==== Auth hooks ====
CREATE TRIGGER set_default_app_role_trigger
    BEFORE INSERT ON auth.users
    FOR EACH ROW EXECUTE FUNCTION public.set_default_app_role();

CREATE TRIGGER sync_profile_from_auth_trigger
    AFTER INSERT OR UPDATE ON auth.users
    FOR EACH ROW EXECUTE FUNCTION public.sync_profile_from_auth();

-- ==== Realtime ====
ALTER PUBLICATION supabase_realtime ADD TABLE public.crm_leads, public.pipeline_runs;

-- ==== Required rows ====
INSERT INTO public.team_settings (id) VALUES (true);
