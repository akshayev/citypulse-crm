-- Phase 9b: the cities and niches that exist, for filter and team suggestions.
--
-- The app used to read up to 1,000 or 2,000 shop rows and de-duplicate them in
-- the browser, which silently missed places on a bigger list. This returns one
-- JSON value (so PostgREST's row cap doesn't apply). Invoker rights: row level
-- security still decides which businesses a user can see.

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
