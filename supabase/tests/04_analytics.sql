-- Sales analytics and the leaderboard (Phase 7). Dates are in March 2020 so
-- they never depend on today.
SELECT pg_temp.mk('a' || g) FROM generate_series(1, 7) g;
CREATE TEMP TABLE t AS
SELECT l.id, row_number() OVER (ORDER BY l.place_id) AS n FROM crm_leads l;
GRANT SELECT ON t TO authenticated, anon;

-- owners
UPDATE crm_leads SET assigned_to = :'r1' WHERE id IN (SELECT id FROM t WHERE n IN (1,2,3,4));
UPDATE crm_leads SET assigned_to = :'r2' WHERE id IN (SELECT id FROM t WHERE n IN (5,6));
UPDATE crm_leads SET assigned_to = :'adm' WHERE id IN (SELECT id FROM t WHERE n = 7);
-- history: L4 went interested before it was lost; L7 is at proposal
UPDATE crm_leads SET status = 'interested' WHERE id = (SELECT id FROM t WHERE n = 4);
UPDATE crm_leads SET status = 'proposal' WHERE id = (SELECT id FROM t WHERE n = 7);
-- closes
UPDATE crm_leads SET status = 'won', deal_value = 1000, heat_score = 80 WHERE id = (SELECT id FROM t WHERE n = 1);
UPDATE crm_leads SET status = 'won', deal_value = 3000, heat_score = 50 WHERE id = (SELECT id FROM t WHERE n = 2);
UPDATE crm_leads SET status = 'won', deal_value = 5000, heat_score = 50 WHERE id = (SELECT id FROM t WHERE n = 3);
UPDATE crm_leads SET status = 'lost', lost_reason = 'not_interested', heat_score = 20 WHERE id = (SELECT id FROM t WHERE n = 4);
UPDATE crm_leads SET status = 'won', deal_value = 2000, heat_score = 80 WHERE id = (SELECT id FROM t WHERE n = 5);
UPDATE crm_leads SET status = 'lost', lost_reason = 'too_expensive', heat_score = 80 WHERE id = (SELECT id FROM t WHERE n = 6);
-- dates (separate updates so the status triggers don't overwrite them)
UPDATE crm_leads l SET closed_at = pg_temp.ist(v.closed), created_at = pg_temp.ist(v.created), assigned_at = pg_temp.ist(v.created)
FROM t JOIN (VALUES
  (1, '2020-03-10 12:00', '2020-03-01 12:00'),
  (2, '2020-03-31 23:30', '2020-03-05 10:00'),   -- last evening of the range: in
  (3, '2020-04-01 00:10', '2020-03-25 10:00'),   -- just after midnight: out
  (4, '2020-03-15 12:00', '2020-03-02 10:00'),
  (5, '2020-02-20 12:00', '2020-02-01 10:00'),   -- previous period
  (6, '2020-03-20 12:00', '2020-03-04 10:00')
) v(n, closed, created) ON v.n = t.n
WHERE l.id = t.id;
UPDATE crm_leads SET created_at = pg_temp.ist('2020-03-03 10:00'), assigned_at = pg_temp.ist('2020-03-03 10:00')
WHERE id = (SELECT id FROM t WHERE n = 7);

-- effort
INSERT INTO lead_activity (lead_id, type, meta, created_by, created_at)
SELECT (SELECT id FROM t WHERE n = v.n), v.type, v.meta::jsonb, v.who::uuid, pg_temp.ist(v.at)
FROM (VALUES
  (4, 'call', '{"outcome":"interested","status_from":"new","status_to":"interested"}', :'r1', '2020-03-02 11:00'),
  (1, 'call', '{"outcome":"no_answer","status_from":"new","status_to":"contacted"}', :'r1', '2020-03-02 12:00'),
  (1, 'whatsapp', '{"outcome":"sent","status_from":"contacted","status_to":"contacted"}', :'r1', '2020-03-03 12:00'),
  (2, 'visit', '{"outcome":"met_interested","status_from":"contacted","status_to":"interested"}', :'r1', '2020-03-06 12:00'),
  (2, 'checkin', '{"verified":true,"distance_m":20}', :'r1', '2020-03-06 11:59'),
  (3, 'checkin', '{"verified":false,"distance_m":900}', :'r1', '2020-03-07 11:59'),
  (6, 'call', '{"outcome":"busy","status_from":"new","status_to":"contacted"}', :'r2', '2020-03-05 12:00'),
  (1, 'call', '{"outcome":"no_answer","status_from":"new","status_to":"contacted"}', :'r1', '2020-02-15 12:00')
) v(n, type, meta, who, at);

-- 1. helper
SELECT pg_temp.ok(NOT _is_positive_outcome('{"outcome":"no_answer","status_from":"new","status_to":"contacted"}'), 'no answer isn''t positive');
SELECT pg_temp.ok(_is_positive_outcome('{"outcome":"no_answer","status_from":"interested","status_to":"proposal"}'), 'moving past contacted is positive');
SELECT pg_temp.ok(NOT _is_positive_outcome('{"outcome":"x","status_from":"proposal","status_to":"lost"}'), 'lost isn''t positive');
SELECT pg_temp.ok(NOT _is_positive_outcome('{"status_from":"bogus","status_to":"won"}'), 'unknown stage text is ignored, no error');

-- 2. rep 1, March
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
CREATE TEMP TABLE s1 AS SELECT sales_stats('2020-03-01', '2020-03-31', :'r2') AS j;
RESET ROLE;
SELECT pg_temp.ok((SELECT j->>'owner' FROM s1) = :'r1', 'a rep asking for a teammate gets their own numbers');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'won')::int FROM s1) = 2, 'rep won = 2 (23:30 IST on the last day in, 00:10 next day out)');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'revenue')::numeric FROM s1) = 4000, 'rep revenue 4000');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'avg_deal')::numeric FROM s1) = 2000, 'rep avg deal 2000');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'lost')::int FROM s1) = 1, 'rep lost 1');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'win_rate')::numeric FROM s1) = 0.6667, 'rep win rate 2/3');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'attempts')::int FROM s1) = 4, 'rep attempts 4');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'positive')::int FROM s1) = 2, 'rep positive 2');
SELECT pg_temp.ok((SELECT (j->'kpis'->'current'->>'new_leads')::int FROM s1) = 4, 'rep new = assigned in range (4)');
SELECT pg_temp.ok((SELECT (j->'kpis'->'previous'->>'attempts')::int FROM s1) = 1, 'previous period attempts 1');
SELECT pg_temp.ok((SELECT (j->'kpis'->'previous'->>'won')::int FROM s1) = 0, 'previous period won 0');
SELECT pg_temp.ok((SELECT j->'kpis'->'previous'->'win_rate' FROM s1) = 'null'::jsonb, 'win rate is null with nothing closed');
SELECT pg_temp.ok((SELECT j->>'unit' FROM s1) = 'day' AND (SELECT jsonb_array_length(j->'trend') FROM s1) = 31, '31 daily buckets');
SELECT pg_temp.ok((SELECT e->>'won' FROM s1, jsonb_array_elements(j->'trend') e WHERE e->>'start' = '2020-03-10') = '1', 'win lands on 10 March');
SELECT pg_temp.ok((SELECT e->>'won' FROM s1, jsonb_array_elements(j->'trend') e WHERE e->>'start' = '2020-03-31') = '1', 'late-evening win lands on 31 March');
SELECT pg_temp.ok((SELECT string_agg(e->>'n', ',' ORDER BY ord) FROM s1, jsonb_array_elements(j->'funnel') WITH ORDINALITY x(e, ord)) = '4,4,4,3,3,3', 'rep funnel 4,4,4,3,3,3 (interested-then-lost counts as interested)');
SELECT pg_temp.ok((SELECT string_agg((e->>'won') || '/' || (e->>'lost'), ',') FROM s1, jsonb_array_elements(j->'bands') e) = '1/0,1/0,0/1', 'rep bands hot 1/0 warm 1/0 cold 0/1');
SELECT pg_temp.ok((SELECT j->'effort' FROM s1) @> '{"calls":2,"calls_positive":1,"whatsapp":1,"whatsapp_positive":0,"visits":1,"visits_positive":1,"checkins":2,"checkins_verified":1}', 'rep effort by channel');
SELECT pg_temp.ok((SELECT j->'lost_reasons' FROM s1) = '[{"n":1,"reason":"not_interested"}]', 'rep lost reasons');
SELECT pg_temp.ok((SELECT sum((e->>'leads')::int) FROM s1, jsonb_array_elements(j->'cities') e)
                  = (SELECT count(*) FROM crm_leads WHERE assigned_to = :'r1'
                       AND (status NOT IN ('won','lost') OR (closed_at >= pg_temp.ist('2020-03-01') AND closed_at < pg_temp.ist('2020-04-01')))),
                  'rep city rows add up to open + closed-in-range leads');
SELECT pg_temp.ok((SELECT sum((e->>'revenue')::numeric) FROM s1, jsonb_array_elements(j->'niches') e) = 4000, 'niche revenue adds up');
SELECT pg_temp.ok((SELECT sum((e->>'n')::int) FROM s1, jsonb_array_elements(j->'pipeline') e)
                  = (SELECT count(*) FROM crm_leads WHERE assigned_to = :'r1' AND status NOT IN ('won','lost')), 'pipeline = rep''s open leads');

-- 3. admin: everyone, and one person
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
CREATE TEMP TABLE sa AS SELECT sales_stats('2020-03-01', '2020-03-31') AS j;
CREATE TEMP TABLE sa1 AS SELECT sales_stats('2020-03-01', '2020-03-31', :'r1') AS j;
CREATE TEMP TABLE sq AS SELECT sales_stats('2020-01-01', '2020-03-31') AS j;
RESET ROLE;
SELECT pg_temp.ok((SELECT j->'kpis' FROM sa1) = (SELECT j->'kpis' FROM s1), 'admin picking rep 1 sees rep 1''s numbers');
SELECT pg_temp.ok((SELECT j->'kpis'->'current' FROM sa) @> '{"won":2,"lost":2,"revenue":4000,"win_rate":0.5,"attempts":5,"positive":2,"new_leads":6}', 'everyone KPIs');
SELECT pg_temp.ok((SELECT j->'kpis'->'previous' FROM sa) @> '{"won":1,"revenue":2000}', 'everyone previous period');
SELECT pg_temp.ok((SELECT string_agg(e->>'n', ',' ORDER BY ord) FROM sa, jsonb_array_elements(j->'funnel') WITH ORDINALITY x(e, ord)) = '6,6,5,4,3,3', 'everyone funnel 6,6,5,4,3,3 (a logged call counts as contacted)');
SELECT pg_temp.ok((SELECT j->'bands'->0 FROM sa) @> '{"band":"hot","won":1,"lost":1,"win_rate":0.5}', 'hot band 1 of 2');
SELECT pg_temp.ok((SELECT jsonb_array_length(j->'lost_reasons') FROM sa) = 2, 'two lost reasons');
SELECT pg_temp.ok((SELECT j->>'unit' FROM sq) = 'week' AND (SELECT jsonb_array_length(j->'trend') FROM sq) = 14, '91 days -> 14 Monday weeks');
SELECT pg_temp.ok((SELECT j->'trend'->0->>'start' FROM sq) = '2019-12-30', 'first week starts Monday 30 Dec');
SELECT pg_temp.ok((SELECT bool_and((b->>'start')::date - (a->>'start')::date = 7)
                   FROM sq, generate_series(0, 12) i,
                        LATERAL (SELECT j->'trend'->i AS a, j->'trend'->(i+1) AS b) p), 'weekly buckets have no gaps');
SELECT pg_temp.ok((SELECT sum((e->>'won')::int) FROM sq, jsonb_array_elements(j->'trend') e) = 3, 'quarter trend wins = 3');

-- 4. validation and access
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$SELECT sales_stats('2020-03-31', '2020-03-01')$q$, '22023', 'from after to refused');
SELECT pg_temp.fails($q$SELECT sales_stats('2019-01-01', '2020-03-01')$q$, '22023', 'more than 400 days refused');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.fails($q$SELECT sales_stats('2020-03-01', '2020-03-31')$q$, '42501', 'anon can''t run sales_stats');
SELECT pg_temp.fails($q$SELECT * FROM team_leaderboard('2020-03-01', '2020-03-31')$q$, '42501', 'anon can''t run the leaderboard');
RESET ROLE;
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$SELECT _sales_kpis(NULL, now() - interval '1 year', now())$q$, '42501', 'reps can''t call the inner helper');
SELECT pg_temp.fails($q$UPDATE team_settings SET leaderboard_visible = true$q$, '42501', 'reps can''t flip the switch directly');
SELECT pg_temp.fails($q$SELECT set_leaderboard_visible(true)$q$, '42501', 'reps can''t flip the switch');
SELECT pg_temp.fails($q$SELECT * FROM team_leaderboard('2020-03-01', '2020-03-31')$q$, '42501', 'leaderboard hidden from reps by default');
RESET ROLE;

SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
CREATE TEMP TABLE lb_admin AS SELECT * FROM team_leaderboard('2020-03-01', '2020-03-31');
SELECT set_leaderboard_visible(true);
RESET ROLE;
SELECT pg_temp.ok((SELECT updated_by FROM team_settings) = :'adm', 'switch records who changed it');
SELECT pg_temp.ok((SELECT count(*) FROM lb_admin) = (SELECT count(*) FROM profiles WHERE active), 'admin sees every active teammate');

SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
CREATE TEMP TABLE lb AS SELECT * FROM team_leaderboard('2020-03-01', '2020-03-31');
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM lb) > 0, 'rep sees the leaderboard once shared');
SELECT pg_temp.ok((SELECT won = 2 AND revenue = 4000 AND calls = 2 AND whatsapp = 1 AND visits = 1 AND checkins_verified = 1 AND positive = 2 FROM lb WHERE id = :'r1'), 'rep 1 leaderboard row');
SELECT pg_temp.ok((SELECT won = 0 AND win_rate = 0 AND calls = 1 FROM lb WHERE id = :'r2'), 'rep 2 row (lost one, won none in March)');
SELECT pg_temp.ok((SELECT id FROM lb LIMIT 1) = :'r1', 'sorted by revenue');
SELECT pg_temp.ok((SELECT bool_and(row_to_json(lb)::text NOT LIKE '%@%') FROM lb), 'no email addresses in the leaderboard');
SELECT pg_temp.ok((SELECT leaderboard_visible FROM team_settings), 'members can read the switch');

