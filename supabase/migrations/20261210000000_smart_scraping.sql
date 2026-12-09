-- ==============================================================================
-- Phase 1 — smart scraping (new-only), duplicate detection, photos
-- ==============================================================================
-- * Each run continues from where the last stopped (scrape_cursors), widens to
--   city areas when a query is exhausted (city_areas) and keeps only businesses
--   that are not known / rejected / DNC / duplicates (classify_scrape_candidates).
-- * Uncertain matches go to an admin review list (duplicate_candidates).
-- * SerpApi searches are metered per month (reserve_serpapi_search).
-- * cleaned_shops keeps the Google Maps thumbnail + cid for photos / Maps links.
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
