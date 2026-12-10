-- Shared setup for every suite. scripts/run_sql_tests.sh runs it inside a
-- transaction that is always rolled back, so nothing here is ever saved.
--
-- It empties the app tables first, so suites see only their own data even on a
-- database that already has some.

CREATE FUNCTION pg_temp.become(u uuid) RETURNS void LANGUAGE sql AS $$
    SELECT set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
$$;
CREATE FUNCTION pg_temp.ok(c boolean, msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF c IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', msg; END IF;
    RAISE NOTICE 'ok: %', msg;
END $$;
-- The statement must fail with this SQLSTATE.
CREATE FUNCTION pg_temp.fails(q text, code text, msg text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE q;
    RAISE EXCEPTION 'FAIL (no error): %', msg;
EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
    IF SQLSTATE <> code THEN RAISE EXCEPTION 'FAIL: % got % %', msg, SQLSTATE, SQLERRM; END IF;
    RAISE NOTICE 'ok: % (%)', msg, SQLSTATE;
END $$;
-- A time written in India time.
CREATE FUNCTION pg_temp.ist(t text) RETURNS timestamptz LANGUAGE sql AS $$
    SELECT t::timestamp AT TIME ZONE 'Asia/Kolkata'
$$;
-- The lead id that pg_temp.mk() gives a key.
CREATE FUNCTION pg_temp.id(key text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
    SELECT md5(key)::uuid
$$;
-- One business (place_id = key) and its lead.
CREATE FUNCTION pg_temp.mk(
    key text,
    city text DEFAULT 'Kochi',
    niche text DEFAULT 'salons',
    owner uuid DEFAULT NULL,
    lat float8 DEFAULT NULL,
    lng float8 DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO cleaned_shops (place_id, shop_name, phone, address, city, niche, lat_lng)
    VALUES (key, 'Shop ' || key, NULL, key || ' Road', city, niche,
            CASE WHEN lat IS NULL THEN NULL ELSE point(lat, lng) END);
    INSERT INTO crm_leads (id, place_id, heat_score, reasoning, assigned_to)
    VALUES (md5(key)::uuid, key, 50, 'fixture', owner);
    RETURN md5(key)::uuid;
END $$;

GRANT EXECUTE ON FUNCTION pg_temp.become(uuid), pg_temp.ok(boolean, text),
    pg_temp.fails(text, text, text), pg_temp.ist(text), pg_temp.id(text)
    TO authenticated, anon, service_role;

TRUNCATE audit_log, visit_stops, lead_activity, crm_leads, cleaned_shops, raw_scrapes,
         dnc_registry, duplicate_candidates, pipeline_runs, scrape_schedules, scrape_cursors,
         city_areas, dlq_tasks, daily_api_usage, push_subscriptions, reminder_log,
         saved_filters, profiles CASCADE;
INSERT INTO team_settings (id) VALUES (true) ON CONFLICT (id) DO NOTHING;
UPDATE team_settings SET leaderboard_visible = false, contact_cap = 3, contact_window_days = 7,
       retention_last_run = NULL, retention_last_counts = NULL, updated_by = NULL;

-- An admin and three sales reps. rep1 has no name on purpose.
\set adm '00000000-0000-4000-a000-000000000001'
\set r1 '00000000-0000-4000-a000-000000000002'
\set r2 '00000000-0000-4000-a000-000000000003'
\set r3 '00000000-0000-4000-a000-000000000004'
INSERT INTO auth.users (id, instance_id, aud, role, email, raw_app_meta_data, raw_user_meta_data)
VALUES
 (:'adm', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sqltest-admin@example.invalid', '{"role":"admin"}', '{"full_name":"Admin Test"}'),
 (:'r1',  '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sqltest-rep1@example.invalid',  '{"role":"sales_rep"}', '{}'),
 (:'r2',  '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sqltest-rep2@example.invalid',  '{"role":"sales_rep"}', '{"full_name":"Rep 2"}'),
 (:'r3',  '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sqltest-rep3@example.invalid',  '{"role":"sales_rep"}', '{"full_name":"Rep 3"}');
