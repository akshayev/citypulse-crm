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
