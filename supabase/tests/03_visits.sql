-- Map pins, visit plans and check-ins (Phase 6).
SELECT pg_temp.mk('v' || lpad(g::text, 2, '0'), 'Kochi', 'salons', NULL, 9.93 + g * 0.002, 76.26 + g * 0.002)
FROM generate_series(1, 30) g;
CREATE TEMP TABLE t AS
SELECT l.id, row_number() OVER (ORDER BY s.place_id) AS n, s.lat_lng[0] AS lat, s.lat_lng[1] AS lng
FROM crm_leads l JOIN cleaned_shops s USING (place_id)
ORDER BY s.place_id LIMIT 5;
UPDATE crm_leads SET assigned_to = :'adm' WHERE id = (SELECT id FROM t WHERE n = 4);
UPDATE crm_leads SET assigned_to = :'r1' WHERE id = (SELECT id FROM t WHERE n = 5);
GRANT SELECT ON t TO authenticated, anon;
CREATE TEMP VIEW tid AS SELECT n, id FROM t;
GRANT SELECT ON tid TO authenticated;

-- 1. map_leads follows visibility
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM map_leads()) > 0, 'rep gets pins');
SELECT pg_temp.ok((SELECT bool_and(assigned_to IS NULL OR assigned_to = :'r1') FROM map_leads()), 'rep pins: own + pool only');
SELECT pg_temp.ok((SELECT bool_and(status NOT IN ('won','lost')) FROM map_leads()), 'won/lost hidden by default');
SELECT pg_temp.ok((SELECT bool_and(assigned_to IS NULL) FROM map_leads('{"owner":"unassigned"}')), 'owner filter applies');
SELECT pg_temp.ok((SELECT bool_and(lat BETWEEN -90 AND 90 AND lng BETWEEN -180 AND 180) FROM map_leads()), 'coordinates look sane');
RESET ROLE;
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM map_leads()) > (SELECT count(*) FROM map_leads('{"owner":"unassigned"}')), 'admin sees more than the pool');
RESET ROLE;

-- 2. plans
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok(plan_add(ARRAY[(SELECT id FROM tid WHERE n=1),(SELECT id FROM tid WHERE n=4),(SELECT id FROM tid WHERE n=5),(SELECT id FROM tid WHERE n=1)]) = 2, 'plan_add skips the admin''s lead and duplicates');
SELECT pg_temp.ok(plan_add(ARRAY[(SELECT id FROM tid WHERE n=1)]) = 0, 're-adding is a no-op');
SELECT pg_temp.ok((SELECT jsonb_array_length(visit_plan()->'stops')) = 2, 'plan has 2 stops');
SELECT pg_temp.ok((SELECT visit_plan()->'stops'->0->'lead'->>'id') = (SELECT id FROM tid WHERE n=1)::text, 'first stop is first added');
SELECT pg_temp.ok((SELECT bool_and(in_plan_today) FROM map_leads() WHERE id IN (SELECT id FROM tid WHERE n IN (1,5))), 'map marks planned leads');
SELECT plan_reorder(ARRAY[(SELECT id FROM tid WHERE n=5),(SELECT id FROM tid WHERE n=1)]);
SELECT pg_temp.ok((SELECT visit_plan()->'stops'->0->'lead'->>'id') = (SELECT id FROM tid WHERE n=5)::text, 'reorder works');
SELECT pg_temp.fails($q$SELECT plan_add((SELECT array_agg(id) FROM map_leads() LIMIT 1))$q$, '22023', 'more than 25 stops refused');
SELECT pg_temp.fails($q$SELECT plan_add(ARRAY[gen_random_uuid()], _ist_today() - 5)$q$, '22023', 'past date refused');
RESET ROLE;
-- rep2 can't see rep1's plan rows; admin can
SELECT pg_temp.become(:'r2'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM visit_stops) = 0, 'rep2 sees no rows of rep1''s plan');
SELECT pg_temp.fails($q$INSERT INTO visit_stops (lead_id) VALUES ((SELECT id FROM tid WHERE n=2))$q$, '42501', 'no direct inserts');
-- teammate claims a planned pool lead
SELECT claim_lead((SELECT id FROM tid WHERE n=1));
RESET ROLE;
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM visit_stops) = 2, 'admin sees plan rows');
RESET ROLE;
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT (visit_plan()->>'hidden')::int) = 1 AND jsonb_array_length(visit_plan()->'stops') = 1, 'stop claimed by teammate drops out and is counted');

-- 3. check-in
SELECT pg_temp.ok((SELECT (check_in_visit((SELECT id FROM tid WHERE n=5), (SELECT lat FROM t WHERE n=5) + 0.00018, (SELECT lng FROM t WHERE n=5), 12)->>'verified')::boolean), 'check-in 20 m away is verified');
SELECT pg_temp.ok((SELECT (meta->>'distance_m')::int BETWEEN 15 AND 25 FROM lead_activity WHERE lead_id = (SELECT id FROM tid WHERE n=5) AND type='checkin'), 'distance recorded (~20 m)');
SELECT pg_temp.ok((SELECT (check_in_visit((SELECT id FROM tid WHERE n=5), 0, 0, 5)->>'repeat')::boolean), 'repeat within 10 min returns the first');
SELECT pg_temp.ok((SELECT count(*) FROM lead_activity WHERE lead_id = (SELECT id FROM tid WHERE n=5) AND type='checkin') = 1, 'only one check-in stored');
SELECT pg_temp.ok((SELECT visit_plan()->'stops'->0->>'visited_at') IS NOT NULL, 'stop marked visited');
SELECT pg_temp.ok(NOT (SELECT (check_in_visit((SELECT id FROM tid WHERE n=3), (SELECT lat FROM t WHERE n=3) + 0.027, (SELECT lng FROM t WHERE n=3), 2000)->>'verified')::boolean), '3 km away is not verified, even with rough GPS');
RESET ROLE;
SELECT pg_temp.ok((SELECT assigned_to = :'r1' AND assigned_via = 'claim' FROM crm_leads WHERE id = (SELECT id FROM t WHERE n=3)), 'checking in claims a pool lead');
SELECT pg_temp.ok((SELECT count(*) FROM lead_activity WHERE lead_id = (SELECT id FROM t WHERE n=3) AND type='assignment') = 1, 'claim logged');
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$SELECT check_in_visit((SELECT id FROM tid WHERE n=4), 10, 76, 10)$q$, '42501', 'no check-in on a teammate''s lead');
SELECT pg_temp.fails($q$SELECT check_in_visit((SELECT id FROM tid WHERE n=2), 95, 76, 10)$q$, '22023', 'bad latitude refused');
SELECT pg_temp.fails($q$SELECT check_in_visit((SELECT id FROM tid WHERE n=2), 10, 76, 6000)$q$, '22023', 'very rough GPS refused');
SELECT plan_remove((SELECT id FROM tid WHERE n=5));
SELECT pg_temp.ok((SELECT count(*) FROM visit_stops WHERE lead_id = (SELECT id FROM tid WHERE n=5)) = 0 AND (SELECT count(*) FROM visit_stops) = 1, 'plan_remove (the claimed stop stays hidden)');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.fails($q$SELECT * FROM map_leads()$q$, '42501', 'anon can''t call map_leads');
RESET ROLE;
