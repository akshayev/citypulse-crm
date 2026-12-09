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
CREATE TYPE lead_status AS ENUM ('new', 'contacting', 'won', 'lost');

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
