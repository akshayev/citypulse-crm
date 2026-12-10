-- ==============================================================================
-- CityPulse CRM — Supabase PostgreSQL Schema
-- Medallion Architecture: Bronze → Silver → Gold
-- Source: 02-Database-Schema.md
-- ==============================================================================

-- Enable required extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "postgis";

-- ==============================================================================
-- BRONZE LAYER: Raw Scrapes
-- Stores the initial payload from SerpApi/Selenium as raw JSONB
-- ==============================================================================
CREATE TABLE IF NOT EXISTS raw_scrapes (
    id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    raw_data    JSONB NOT NULL,
    city        VARCHAR(255),
    niche       VARCHAR(255),
    source      VARCHAR(50) DEFAULT 'serpapi',  -- 'serpapi' or 'selenium'
    scraped_at  TIMESTAMPTZ DEFAULT NOW(),
    created_by  UUID REFERENCES auth.users(id)
);

-- ==============================================================================
-- SILVER LAYER: Cleaned Shops
-- Filtered, normalized data with DNC cross-check applied
-- ==============================================================================
CREATE TABLE IF NOT EXISTS cleaned_shops (
    place_id    VARCHAR(255) PRIMARY KEY,
    shop_name   VARCHAR(500) NOT NULL,
    phone       VARCHAR(50),
    website     TEXT,
    address     TEXT,
    city        VARCHAR(255),
    niche       VARCHAR(255),
    lat_lng     POINT,
    rating      DECIMAL(2,1),
    review_count INTEGER DEFAULT 0,
    is_active   BOOLEAN DEFAULT TRUE,  -- Soft delete flag (spec: 03-Security)
    raw_scrape_id UUID REFERENCES raw_scrapes(id),
    cleaned_at  TIMESTAMPTZ DEFAULT NOW()
);

-- ==============================================================================
-- GOLD LAYER: CRM Leads (Sales Interface)
-- AI-scored leads with pipeline status for Kanban board
-- ==============================================================================
CREATE TYPE lead_status AS ENUM ('new', 'contacted', 'interested', 'proposal', 'negotiating', 'won', 'lost');

CREATE TABLE IF NOT EXISTS crm_leads (
    id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    place_id    VARCHAR(255) UNIQUE REFERENCES cleaned_shops(place_id) ON DELETE CASCADE,
    heat_score  INTEGER CHECK (heat_score >= 0 AND heat_score <= 100),
    reasoning   TEXT,
    status      lead_status DEFAULT 'new',
    assigned_to UUID REFERENCES auth.users(id),
    pitch_script TEXT,
    column_order INTEGER DEFAULT 0,  -- Sort order within Kanban column
    tags        TEXT[] NOT NULL DEFAULT '{}',  -- D2: free-form labels
    created_at  TIMESTAMPTZ DEFAULT NOW(),
    updated_at  TIMESTAMPTZ DEFAULT NOW()
);

-- Auto-update the updated_at timestamp
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER crm_leads_updated_at
    BEFORE UPDATE ON crm_leads
    FOR EACH ROW
    EXECUTE FUNCTION update_updated_at_column();

-- ==============================================================================
-- SYSTEM TABLES: DNC Registry, API Usage, Dead Letter Queue
-- ==============================================================================

-- Do Not Contact Registry (Global Blocklist)
CREATE TABLE IF NOT EXISTS dnc_registry (
    id              UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    phone           VARCHAR(50) UNIQUE,
    website_domain  VARCHAR(500) UNIQUE,
    reason          TEXT,
    blocked_at      TIMESTAMPTZ DEFAULT NOW(),
    blocked_by      UUID REFERENCES auth.users(id)
);

-- FinOps: Daily API Usage Tracking (Billing Protection)
CREATE TABLE IF NOT EXISTS daily_api_usage (
    date            DATE PRIMARY KEY DEFAULT CURRENT_DATE,
    gemini_calls    INTEGER DEFAULT 0,
    scraper_runs    INTEGER DEFAULT 0,
    updated_at      TIMESTAMPTZ DEFAULT NOW()
);

-- RPC for atomic FinOps Gemini increment and check
CREATE OR REPLACE FUNCTION increment_gemini_calls(max_calls INTEGER)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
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

-- RPC for atomic FinOps Scraper increment and check
CREATE OR REPLACE FUNCTION increment_scraper_runs(max_runs INTEGER)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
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

-- Dead Letter Queue: Failed tasks for retry
CREATE TABLE IF NOT EXISTS dlq_tasks (
    task_id         UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    task_type       VARCHAR(50) NOT NULL,  -- 'scrape', 'clean', 'score'
    payload         JSONB NOT NULL,
    error_message   TEXT,
    retry_count     INTEGER DEFAULT 0,
    max_retries     INTEGER DEFAULT 5,
    next_retry_at   TIMESTAMPTZ,
    status          VARCHAR(20) DEFAULT 'pending',  -- 'pending', 'retrying', 'failed', 'resolved'
    created_at      TIMESTAMPTZ DEFAULT NOW(),
    updated_at      TIMESTAMPTZ DEFAULT NOW()
);

-- ==============================================================================
-- INDEXES for performance
-- ==============================================================================
CREATE INDEX idx_crm_leads_status ON crm_leads(status);
CREATE INDEX idx_crm_leads_assigned ON crm_leads(assigned_to);
CREATE INDEX idx_crm_leads_heat ON crm_leads(heat_score DESC);
CREATE INDEX idx_crm_leads_tags ON crm_leads USING GIN (tags);
CREATE INDEX idx_cleaned_shops_city ON cleaned_shops(city);
CREATE INDEX idx_cleaned_shops_active ON cleaned_shops(is_active);
CREATE INDEX idx_dlq_status ON dlq_tasks(status);
CREATE INDEX idx_dlq_retry ON dlq_tasks(next_retry_at) WHERE status = 'pending';

-- ==============================================================================
-- PIPELINE RUNS: per-scrape job tracking (live status + observability backbone)
-- ==============================================================================
CREATE TABLE IF NOT EXISTS pipeline_runs (
    id            UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    city          VARCHAR(255),
    niche         VARCHAR(255),
    status        VARCHAR(20) NOT NULL DEFAULT 'queued',  -- queued|bronze|silver|gold|done|failed
    bronze_count  INTEGER DEFAULT 0,
    silver_count  INTEGER DEFAULT 0,
    gold_count    INTEGER DEFAULT 0,
    blocked_count INTEGER DEFAULT 0,           -- DNC-blocked at Silver
    dq_failed     INTEGER DEFAULT 0,           -- data-quality rejects at Silver
    gemini_calls  INTEGER DEFAULT 0,
    groq_calls    INTEGER DEFAULT 0,
    llm_cost_usd  NUMERIC(12,6) DEFAULT 0,
    error         TEXT,
    created_by    UUID REFERENCES auth.users(id),
    started_at    TIMESTAMPTZ DEFAULT NOW(),
    finished_at   TIMESTAMPTZ
);
CREATE INDEX idx_pipeline_runs_started ON pipeline_runs(started_at DESC);

-- ==============================================================================
-- LEAD ACTIVITY (D1 — notes & timeline; status changes auto-logged by trigger)
-- ==============================================================================
CREATE TABLE lead_activity (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    lead_id     uuid NOT NULL REFERENCES crm_leads(id) ON DELETE CASCADE,
    type        text NOT NULL CHECK (type IN ('note', 'status_change', 'pitch', 'assignment')),
    content     text CHECK (content IS NULL OR char_length(content) <= 4000),
    meta        jsonb,
    created_by  uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_lead_activity_lead_id_created_at ON lead_activity (lead_id, created_at DESC);

-- Auto-log status changes (SECURITY DEFINER so the audit row is never suppressed).
CREATE OR REPLACE FUNCTION log_lead_status_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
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
CREATE TRIGGER trg_log_lead_status_change
    AFTER UPDATE OF status ON crm_leads
    FOR EACH ROW EXECUTE FUNCTION log_lead_status_change();

-- ==============================================================================
-- SAVED FILTERS (D4 — per-user advanced-search presets)
-- ==============================================================================
CREATE TABLE saved_filters (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
    name        text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 60),
    query       jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX idx_saved_filters_user ON saved_filters (user_id, created_at DESC);

-- ==============================================================================
-- merge_lead_tags (F2 — non-clobbering tag union for auto-tagging scrapes)
-- Backend-only: EXECUTE revoked from anon/authenticated, granted to service_role.
-- ==============================================================================
CREATE OR REPLACE FUNCTION merge_lead_tags(p_place_ids text[], p_tags text[])
RETURNS void LANGUAGE sql AS $$
  UPDATE crm_leads
  SET tags = (SELECT array(SELECT DISTINCT unnest(coalesce(tags, '{}') || p_tags)))
  WHERE place_id = ANY(p_place_ids);
$$;
REVOKE ALL ON FUNCTION merge_lead_tags(text[], text[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION merge_lead_tags(text[], text[]) TO service_role;

-- ==============================================================================
-- ENABLE REALTIME (Kanban multi-user sync + live job status)
-- ==============================================================================
ALTER PUBLICATION supabase_realtime ADD TABLE crm_leads;
ALTER PUBLICATION supabase_realtime ADD TABLE pipeline_runs;

-- ==============================================================================
-- Lock down FinOps quota RPCs (mirrors migration 20261209000000_lock_down_quota_rpcs)
-- increment_scraper_runs: backend (service role) only.
-- increment_gemini_calls: signed-in users (pitch route) + service role; never anon.
-- ==============================================================================
REVOKE ALL ON FUNCTION increment_scraper_runs(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION increment_scraper_runs(integer) TO service_role;
REVOKE ALL ON FUNCTION increment_gemini_calls(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION increment_gemini_calls(integer) TO authenticated, service_role;
ALTER FUNCTION increment_gemini_calls(integer) SET search_path = public;
ALTER FUNCTION increment_scraper_runs(integer) SET search_path = public;

-- ==============================================================================
-- Gemini quota check + refund (mirrors migration 20261209020000_gemini_quota_check_and_refund)
-- ==============================================================================
CREATE OR REPLACE FUNCTION gemini_quota_available(max_calls integer)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT COALESCE((SELECT gemini_calls FROM daily_api_usage WHERE date = CURRENT_DATE), 0) < max_calls;
$$;

CREATE OR REPLACE FUNCTION refund_gemini_call()
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    UPDATE daily_api_usage SET gemini_calls = GREATEST(gemini_calls - 1, 0) WHERE date = CURRENT_DATE;
$$;

REVOKE ALL ON FUNCTION gemini_quota_available(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION gemini_quota_available(integer) TO authenticated, service_role;
REVOKE ALL ON FUNCTION refund_gemini_call() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION refund_gemini_call() TO service_role;

-- ==============================================================================
-- Data API role grants (mirrors migration 20261209010000_grant_data_api_roles)
-- ==============================================================================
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

-- ==============================================================================
-- Phase 1 — smart scraping (mirror of supabase/migrations/20261210000000_smart_scraping.sql)
-- ==============================================================================
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;

-- ------------------------------------------------------------------------------
-- cleaned_shops: photo, Maps id, domain, types
-- ------------------------------------------------------------------------------
ALTER TABLE cleaned_shops
    ADD COLUMN IF NOT EXISTS thumbnail_url     TEXT,
    ADD COLUMN IF NOT EXISTS serpapi_thumbnail TEXT,
    ADD COLUMN IF NOT EXISTS data_cid          TEXT,
    ADD COLUMN IF NOT EXISTS website_domain    TEXT,
    ADD COLUMN IF NOT EXISTS google_types      TEXT[],
    ADD COLUMN IF NOT EXISTS first_seen_run_id UUID;

CREATE INDEX IF NOT EXISTS idx_cleaned_shops_data_cid ON cleaned_shops(data_cid);
CREATE INDEX IF NOT EXISTS idx_cleaned_shops_domain ON cleaned_shops(website_domain);
CREATE INDEX IF NOT EXISTS idx_cleaned_shops_phone ON cleaned_shops(phone);
CREATE INDEX IF NOT EXISTS idx_cleaned_shops_name_trgm
    ON cleaned_shops USING gin (lower(shop_name) extensions.gin_trgm_ops);

-- Backfill from the Bronze layer (latest raw item per place_id wins).
WITH items AS (
    SELECT DISTINCT ON (item->>'place_id')
        item->>'place_id'          AS place_id,
        item->>'thumbnail'         AS thumbnail,
        item->>'serpapi_thumbnail' AS serpapi_thumbnail,
        item->>'data_cid'          AS data_cid,
        CASE
            WHEN jsonb_typeof(item->'types') = 'array'
                THEN ARRAY(SELECT jsonb_array_elements_text(item->'types'))
            WHEN item ? 'type' THEN ARRAY[item->>'type']
        END                        AS types
    FROM raw_scrapes r, jsonb_array_elements(r.raw_data->'local_results') AS item
    WHERE item ? 'place_id'
    ORDER BY item->>'place_id', r.scraped_at DESC
)
UPDATE cleaned_shops s
SET thumbnail_url     = COALESCE(s.thumbnail_url, i.thumbnail),
    serpapi_thumbnail = COALESCE(s.serpapi_thumbnail, i.serpapi_thumbnail),
    data_cid          = COALESCE(s.data_cid, i.data_cid),
    google_types      = COALESCE(s.google_types, i.types)
FROM items i
WHERE i.place_id = s.place_id;

UPDATE cleaned_shops
SET website_domain = lower(split_part(
        regexp_replace(regexp_replace(website, '^https?://', ''), '^www\.', ''),
        '/', 1))
WHERE website IS NOT NULL AND website <> '' AND website_domain IS NULL;

-- ------------------------------------------------------------------------------
-- dnc_registry: block by Google place id too (businesses with no phone/website)
-- ------------------------------------------------------------------------------
ALTER TABLE dnc_registry
    ADD COLUMN IF NOT EXISTS place_id  VARCHAR(255) UNIQUE,
    ADD COLUMN IF NOT EXISTS shop_name TEXT;

-- ------------------------------------------------------------------------------
-- pipeline_runs: run report
-- ------------------------------------------------------------------------------
ALTER TABLE pipeline_runs
    ADD COLUMN IF NOT EXISTS target_count             INTEGER DEFAULT 20,
    ADD COLUMN IF NOT EXISTS new_count                INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS existing_count           INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS rejected_count           INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS dnc_count                INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS duplicate_count          INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS possible_duplicate_count INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS searches_used            INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS areas_used               TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN IF NOT EXISTS exhausted                BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS message                  TEXT;

-- ------------------------------------------------------------------------------
-- daily_api_usage: SerpApi searches (monthly budget)
-- ------------------------------------------------------------------------------
ALTER TABLE daily_api_usage
    ADD COLUMN IF NOT EXISTS serpapi_searches INTEGER NOT NULL DEFAULT 0;

-- ------------------------------------------------------------------------------
-- scrape_cursors: where the next run continues, per (city, niche, area)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS scrape_cursors (
    id             UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    city_norm      TEXT NOT NULL,
    niche          TEXT NOT NULL,
    area           TEXT NOT NULL DEFAULT '',
    next_start     INTEGER NOT NULL DEFAULT 0,
    exhausted      BOOLEAN NOT NULL DEFAULT FALSE,
    pages_fetched  INTEGER NOT NULL DEFAULT 0,
    started_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),  -- start of the current sweep
    last_run_at    TIMESTAMPTZ,
    -- New businesses fetched beyond a run's target (the page had more than
    -- asked for). The next run uses them first, at no SerpApi cost, so a
    -- business is never skipped just because the cursor moved past it.
    backlog        JSONB NOT NULL DEFAULT '[]'::jsonb,
    UNIQUE (city_norm, niche, area)
);

-- ------------------------------------------------------------------------------
-- city_areas: localities used to widen an exhausted search
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS city_areas (
    id         UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    city_norm  TEXT NOT NULL,
    area       TEXT NOT NULL,
    position   INTEGER NOT NULL DEFAULT 0,
    source     TEXT NOT NULL DEFAULT 'ai' CHECK (source IN ('ai', 'manual')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (city_norm, area)
);

-- ------------------------------------------------------------------------------
-- duplicate_candidates: "possible duplicate" businesses held for admin review
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS duplicate_candidates (
    id             UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    place_id       VARCHAR(255) NOT NULL UNIQUE,
    match_place_id VARCHAR(255),
    item           JSONB NOT NULL,
    city           TEXT,
    niche          TEXT,
    run_id         UUID,
    similarity     REAL,
    distance_m     REAL,
    status         TEXT NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending', 'kept', 'discarded')),
    reviewed_by    UUID REFERENCES auth.users(id),
    reviewed_at    TIMESTAMPTZ,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_duplicate_candidates_status
    ON duplicate_candidates(status, created_at DESC);

-- Placeholder so the policies below can be created on a new database; the
-- real is_admin() (and is_member()) is defined with the profiles table further
-- down and replaces this one. plpgsql, so the missing table isn't checked yet.
DO $do$
BEGIN
    IF to_regprocedure('public.is_admin()') IS NULL THEN
        CREATE FUNCTION public.is_admin() RETURNS boolean LANGUAGE plpgsql STABLE
            AS $f$ BEGIN RETURN false; END $f$;
    END IF;
END
$do$;

-- RLS: the backend (service_role) bypasses RLS; admins may read the new tables
-- and review duplicates; reps see nothing.
ALTER TABLE scrape_cursors ENABLE ROW LEVEL SECURITY;
ALTER TABLE city_areas ENABLE ROW LEVEL SECURITY;
ALTER TABLE duplicate_candidates ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "admin_select_scrape_cursors" ON scrape_cursors;
CREATE POLICY "admin_select_scrape_cursors" ON scrape_cursors
    FOR SELECT TO authenticated USING (is_admin());

DROP POLICY IF EXISTS "admin_all_city_areas" ON city_areas;
CREATE POLICY "admin_all_city_areas" ON city_areas
    FOR ALL TO authenticated USING (is_admin()) WITH CHECK (is_admin());

DROP POLICY IF EXISTS "admin_select_duplicate_candidates" ON duplicate_candidates;
CREATE POLICY "admin_select_duplicate_candidates" ON duplicate_candidates
    FOR SELECT TO authenticated USING (is_admin());

GRANT ALL ON scrape_cursors, city_areas, duplicate_candidates TO service_role;
GRANT SELECT ON scrape_cursors, duplicate_candidates TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON city_areas TO authenticated;

-- ------------------------------------------------------------------------------
-- reserve_serpapi_search: atomic monthly budget check + increment
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION reserve_serpapi_search(max_month INTEGER)
RETURNS BOOLEAN
LANGUAGE plpgsql
SET search_path = public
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

REVOKE ALL ON FUNCTION reserve_serpapi_search(INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION reserve_serpapi_search(INTEGER) TO service_role;

-- ------------------------------------------------------------------------------
-- classify_scrape_candidates: one verdict per scraped business
--   input: jsonb array of {place_id, data_cid, name, phone_norm, domain, lat, lng}
--   verdict (first match wins): dnc, rejected, existing, duplicate,
--   possible_duplicate, new
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION classify_scrape_candidates(
    p JSONB,
    p_similarity REAL DEFAULT 0.8,
    p_distance_m REAL DEFAULT 75
)
RETURNS TABLE (
    place_id       TEXT,
    verdict        TEXT,
    match_place_id TEXT,
    similarity     REAL,
    distance_m     REAL
)
LANGUAGE plpgsql
STABLE
SET search_path = public, extensions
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
            -- 4. Sure duplicate: same phone or website as another shop
            (SELECT 4, 'duplicate', s.place_id::text, NULL::real, NULL::real
             FROM cleaned_shops s
             WHERE s.place_id <> c.pid
               AND ((c.phone IS NOT NULL AND s.phone = c.phone)
                 OR (c.domain IS NOT NULL AND s.website_domain = c.domain))
             LIMIT 1)
            UNION ALL
            -- 5. Possible duplicate: very similar name, very close by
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
            (SELECT 9, 'new', NULL::text, NULL::real, NULL::real)
        ) q
        ORDER BY q.prio
        LIMIT 1
    ) v
    ORDER BY c.ord;
END;
$$;

REVOKE ALL ON FUNCTION classify_scrape_candidates(JSONB, REAL, REAL) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION classify_scrape_candidates(JSONB, REAL, REAL) TO service_role;

-- Phase 1 fix (mirror of supabase/migrations/20261210010000_generic_domains_not_duplicates.sql)
UPDATE cleaned_shops SET website_domain = NULL
WHERE website_domain = ANY(ARRAY['instagram.com', 'facebook.com', 'm.facebook.com', 'fb.com', 'fb.me', 'wa.me', 'wa.link', 'api.whatsapp.com', 'whatsapp.com', 'chat.whatsapp.com', 'linktr.ee', 'bit.ly', 'tinyurl.com', 'beacons.ai', 'taplink.cc', 'linkin.bio', 'about.me', 'sites.google.com', 'google.com', 'g.page', 'goo.gl', 'maps.app.goo.gl', 'maps.google.com', 'business.google.com', 'youtube.com', 'youtu.be', 'twitter.com', 'x.com', 'linkedin.com', 'justdial.com', 'sulekha.com', 'zomato.com', 'swiggy.com', 'practo.com', 'booksy.com', 'fresha.com', 'urbancompany.com', 'indiamart.com', 'tripadvisor.com', 'tripadvisor.in', 'magicpin.in', 'nearbuy.com']);

DELETE FROM dnc_registry
WHERE website_domain = ANY(ARRAY['instagram.com', 'facebook.com', 'm.facebook.com', 'fb.com', 'fb.me', 'wa.me', 'wa.link', 'api.whatsapp.com', 'whatsapp.com', 'chat.whatsapp.com', 'linktr.ee', 'bit.ly', 'tinyurl.com', 'beacons.ai', 'taplink.cc', 'linkin.bio', 'about.me', 'sites.google.com', 'google.com', 'g.page', 'goo.gl', 'maps.app.goo.gl', 'maps.google.com', 'business.google.com', 'youtube.com', 'youtu.be', 'twitter.com', 'x.com', 'linkedin.com', 'justdial.com', 'sulekha.com', 'zomato.com', 'swiggy.com', 'practo.com', 'booksy.com', 'fresha.com', 'urbancompany.com', 'indiamart.com', 'tripadvisor.com', 'tripadvisor.in', 'magicpin.in', 'nearbuy.com'])
  AND phone IS NULL AND place_id IS NULL;

CREATE OR REPLACE FUNCTION classify_scrape_candidates(
    p JSONB,
    p_similarity REAL DEFAULT 0.8,
    p_distance_m REAL DEFAULT 75
)
RETURNS TABLE (
    place_id       TEXT,
    verdict        TEXT,
    match_place_id TEXT,
    similarity     REAL,
    distance_m     REAL
)
LANGUAGE plpgsql
STABLE
SET search_path = public, extensions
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

REVOKE ALL ON FUNCTION classify_scrape_candidates(JSONB, REAL, REAL) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION classify_scrape_candidates(JSONB, REAL, REAL) TO service_role;

-- ==============================================================================
-- Phase 3 — lead workspace + outreach (mirror of supabase/migrations/20261211000000_lead_workspace.sql
-- and 20261211000100_lead_workspace_rpcs.sql; stages are in the lead_status enum above)
-- ==============================================================================
-- ---------------------------------------------------------------------------
-- Outreach fields on crm_leads
-- ---------------------------------------------------------------------------
ALTER TABLE crm_leads
    ADD COLUMN IF NOT EXISTS next_follow_up_at timestamptz,
    ADD COLUMN IF NOT EXISTS last_contacted_at timestamptz,
    ADD COLUMN IF NOT EXISTS last_outcome      text,
    ADD COLUMN IF NOT EXISTS lost_reason       text,
    ADD COLUMN IF NOT EXISTS lost_note         text,
    ADD COLUMN IF NOT EXISTS deal_value        numeric(12,2),
    ADD COLUMN IF NOT EXISTS closed_at         timestamptz;

ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_lost_reason_valid;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_lost_reason_valid CHECK (
    lost_reason IS NULL OR lost_reason IN (
        'not_interested', 'too_expensive', 'has_provider', 'wrong_contact',
        'business_closed', 'do_not_contact', 'other'
    )
);
ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_lost_note_len;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_lost_note_len
    CHECK (lost_note IS NULL OR char_length(lost_note) <= 500);
ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_deal_value_nonneg;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_deal_value_nonneg
    CHECK (deal_value IS NULL OR deal_value >= 0);

-- Every path into Lost (board, bulk, API, SQL) must say why.
ALTER TABLE crm_leads DROP CONSTRAINT IF EXISTS crm_leads_lost_needs_reason;
ALTER TABLE crm_leads ADD CONSTRAINT crm_leads_lost_needs_reason
    CHECK (status <> 'lost' OR lost_reason IS NOT NULL);

-- Keep stage-dependent fields consistent whoever changes the status:
-- closing sets closed_at and clears the follow-up; reopening clears closed_at
-- and the lost reason.
CREATE OR REPLACE FUNCTION crm_leads_stage_fields()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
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

DROP TRIGGER IF EXISTS trg_crm_leads_stage_fields ON crm_leads;
CREATE TRIGGER trg_crm_leads_stage_fields
    BEFORE INSERT OR UPDATE OF status, next_follow_up_at, lost_reason ON crm_leads
    FOR EACH ROW
    EXECUTE FUNCTION crm_leads_stage_fields();

CREATE INDEX IF NOT EXISTS idx_crm_leads_follow_up
    ON crm_leads (next_follow_up_at)
    WHERE next_follow_up_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_crm_leads_last_contacted ON crm_leads (last_contacted_at DESC);
CREATE INDEX IF NOT EXISTS idx_crm_leads_created ON crm_leads (created_at DESC);

-- ---------------------------------------------------------------------------
-- Activity: outreach entries. Written only by log_lead_outcome (the insert
-- policy stays notes-only), so the log can't be forged.
-- ---------------------------------------------------------------------------
ALTER TABLE lead_activity DROP CONSTRAINT IF EXISTS lead_activity_type_check;
ALTER TABLE lead_activity ADD CONSTRAINT lead_activity_type_check CHECK (
    type IN ('note', 'status_change', 'pitch', 'assignment', 'call', 'whatsapp', 'visit')
);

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


-- ===========================================================================
-- Phase 4: Today queue + reminders (supabase/migrations/20261212000000_today_queue.sql)
-- ===========================================================================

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

-- ===========================================================================
-- Phase 5: team — users, roles, assignment (supabase/migrations/20261213000000_team.sql)
-- ===========================================================================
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

-- ===========================================================================
-- Phase 6: map and field visits (supabase/migrations/20261214000000_visits.sql)
-- ===========================================================================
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

-- ===========================================================================
-- Phase 7: sales analytics (supabase/migrations/20261215000000_sales_analytics.sql)
-- ===========================================================================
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


-- ===========================================================================
-- Phase 8: pipeline reliability and scheduled scrapes
-- (supabase/migrations/20261216000000_pipeline_reliability.sql; RLS in rls_policies.sql)
-- ===========================================================================
--
--   * scrape_schedules: an admin picks city, niche, size, weekdays and a time
--     (India time). The backend's scheduler claims due rows every minute with
--     claim_due_schedules(), which advances next_run_at in the same statement,
--     so a schedule never runs twice.
--   * pipeline_runs.trigger / schedule_id: manual, schedule or retry.
--   * DLQ: claim_dlq_tasks() hands each due task to exactly one worker with a
--     lease (a crashed worker's task is picked up again when the lease ends);
--     dlq_fail_retry() books a failed retry in one statement.
--   * scrape_city_suggestions() / scrape_progress(): known cities for the
--     scrape form, and how much of a city + niche is still unsearched.

-- ---------------------------------------------------------------------------
-- 1. Next run time
-- ---------------------------------------------------------------------------

-- The first moment strictly after p_after that falls on one of p_days (ISO
-- weekdays, 1 = Monday) at p_time, India time.
CREATE OR REPLACE FUNCTION _next_schedule_run(p_days smallint[], p_time time, p_after timestamptz)
RETURNS timestamptz
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT min(((d::date + p_time)::timestamp) AT TIME ZONE 'Asia/Kolkata')
    FROM generate_series((p_after AT TIME ZONE 'Asia/Kolkata')::date,
                         (p_after AT TIME ZONE 'Asia/Kolkata')::date + 7,
                         interval '1 day') d
    WHERE extract(isodow FROM d)::smallint = ANY (p_days)
      AND ((d::date + p_time)::timestamp) AT TIME ZONE 'Asia/Kolkata' > p_after
$$;

-- ---------------------------------------------------------------------------
-- 2. scrape_schedules
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS scrape_schedules (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    city         text NOT NULL CHECK (char_length(btrim(city)) BETWEEN 1 AND 120),
    niche        text NOT NULL CHECK (niche IN (
                     'restaurants', 'salons', 'gyms', 'dental clinics', 'real estate agents',
                     'plumbers', 'electricians', 'auto repair', 'pet stores',
                     'photography studios', 'tutoring centers', 'yoga studios', 'bakeries',
                     'laundry services', 'car wash')),
    target       integer NOT NULL DEFAULT 20 CHECK (target IN (10, 20, 40, 60)),
    days         smallint[] NOT NULL,
    run_at       time NOT NULL,
    enabled      boolean NOT NULL DEFAULT true,
    next_run_at  timestamptz,
    last_run_at  timestamptz,
    last_run_id  uuid REFERENCES pipeline_runs(id) ON DELETE SET NULL,
    last_status  text,
    created_by   uuid REFERENCES profiles(id) ON DELETE SET NULL DEFAULT auth.uid(),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT scrape_schedules_days_valid CHECK (
        cardinality(days) BETWEEN 1 AND 7
        AND days <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[]
    )
);

CREATE INDEX IF NOT EXISTS idx_scrape_schedules_due
    ON scrape_schedules (next_run_at) WHERE enabled;

-- Same city, niche, days and time twice is a mistake.
CREATE UNIQUE INDEX IF NOT EXISTS uq_scrape_schedules_same
    ON scrape_schedules (lower(btrim(city)), niche, run_at, days);

-- Tidy the row, enforce the cap and keep next_run_at in step.
CREATE OR REPLACE FUNCTION _scrape_schedules_before()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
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

DROP TRIGGER IF EXISTS trg_scrape_schedules_before ON scrape_schedules;
CREATE TRIGGER trg_scrape_schedules_before
    BEFORE INSERT OR UPDATE ON scrape_schedules
    FOR EACH ROW EXECUTE FUNCTION _scrape_schedules_before();

-- ---------------------------------------------------------------------------
-- 3. pipeline_runs: what started the run
-- ---------------------------------------------------------------------------
ALTER TABLE pipeline_runs
    ADD COLUMN IF NOT EXISTS trigger text NOT NULL DEFAULT 'manual',
    ADD COLUMN IF NOT EXISTS schedule_id uuid REFERENCES scrape_schedules(id) ON DELETE SET NULL;
ALTER TABLE pipeline_runs DROP CONSTRAINT IF EXISTS pipeline_runs_trigger_valid;
ALTER TABLE pipeline_runs ADD CONSTRAINT pipeline_runs_trigger_valid
    CHECK (trigger IN ('manual', 'schedule', 'retry'));
CREATE INDEX IF NOT EXISTS idx_pipeline_runs_schedule ON pipeline_runs (schedule_id, started_at DESC);

-- ---------------------------------------------------------------------------
-- 4. claim_due_schedules — backend only
-- ---------------------------------------------------------------------------
-- Takes the enabled schedules that are due, moves each one's next_run_at on
-- (in the same statement, so no other worker can take it), and returns them
-- with the time they were due. missed = due more than 6 hours ago (the backend
-- was asleep): the worker records a skip instead of running late.
CREATE OR REPLACE FUNCTION claim_due_schedules(p_limit integer DEFAULT 5)
RETURNS TABLE (
    id uuid, city text, niche text, target integer, created_by uuid,
    due_at timestamptz, next_run_at timestamptz, missed boolean
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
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

-- ---------------------------------------------------------------------------
-- 5. DLQ: atomic claim with a lease, atomic failure bookkeeping
-- ---------------------------------------------------------------------------
ALTER TABLE dlq_tasks ADD COLUMN IF NOT EXISTS locked_until timestamptz;
CREATE INDEX IF NOT EXISTS idx_dlq_tasks_due ON dlq_tasks (status, next_retry_at);

CREATE OR REPLACE FUNCTION claim_dlq_tasks(p_limit integer DEFAULT 10, p_lease interval DEFAULT interval '15 minutes')
RETURNS SETOF dlq_tasks
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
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

-- One failed retry: count it, then either schedule the next try (30s * 2^n)
-- or give up at max_retries. Returns the new status.
CREATE OR REPLACE FUNCTION dlq_fail_retry(p_task uuid, p_error text)
RETURNS text
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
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

-- ---------------------------------------------------------------------------
-- 6. Scrape form helpers (admins)
-- ---------------------------------------------------------------------------

-- Cities we know: from leads, the area lists and teammates' cities.
CREATE OR REPLACE FUNCTION scrape_city_suggestions()
RETURNS TABLE (city text, leads bigint)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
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

-- How much of a city + niche has been searched (cursor state).
CREATE OR REPLACE FUNCTION scrape_progress(p_city text, p_niche text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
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

-- ---------------------------------------------------------------------------
-- 7. Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION _next_schedule_run(smallint[], time, timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _scrape_schedules_before() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION claim_due_schedules(integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION claim_dlq_tasks(integer, interval) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION dlq_fail_retry(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scrape_city_suggestions() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scrape_progress(text, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION _next_schedule_run(smallint[], time, timestamptz) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION claim_due_schedules(integer) TO service_role;
GRANT EXECUTE ON FUNCTION claim_dlq_tasks(integer, interval) TO service_role;
GRANT EXECUTE ON FUNCTION dlq_fail_retry(uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION scrape_city_suggestions() TO authenticated;
GRANT EXECUTE ON FUNCTION scrape_progress(text, text) TO authenticated;

-- ===========================================================================
-- Phase 9a: compliance
-- (supabase/migrations/20261217000000_compliance.sql; RLS in rls_policies.sql)
-- ===========================================================================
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

-- RLS and grants: rls_policies.sql (Phase 9).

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

-- No direct removal: rls_policies.sql drops the admin FOR ALL policy (Phase 9).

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


-- ===========================================================================
-- Phase 9b: filter suggestions
-- (supabase/migrations/20261218000000_filter_options.sql)
-- ===========================================================================
CREATE OR REPLACE FUNCTION lead_filter_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public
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

REVOKE ALL ON FUNCTION lead_filter_options() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION lead_filter_options() TO authenticated, service_role;

-- ===========================================================================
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

-- ============================================================================
-- (supabase/migrations/20261219000000_invite_finished.sql)
-- Invited people stay "invited" until they have chosen a password.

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
