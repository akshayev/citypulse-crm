-- Lead list, outcome logging, pitches, push subscriptions and reminders
-- (Phases 3 and 4).
SELECT pg_temp.mk('w1', 'Kochi', 'bakeries'), pg_temp.mk('w2', 'Kochi', 'bakeries'),
       pg_temp.mk('w3', 'Kochi', 'gyms'), pg_temp.mk('w4', 'Thrissur', 'salons'),
       pg_temp.mk('w5', 'Kochi', 'salons', :'adm'), pg_temp.mk('w6', 'Kochi', 'salons', :'r1');
UPDATE cleaned_shops SET shop_name = 'Spice Bakery 005', phone = '+91 98470 00005' WHERE place_id = 'w5';
UPDATE cleaned_shops SET shop_name = 'Corner Bakery 280', phone = '98470 00280' WHERE place_id = 'w1';
UPDATE crm_leads SET heat_score = 90 WHERE place_id = 'w2';
UPDATE crm_leads SET heat_score = 75 WHERE place_id = 'w3';

-- 1. A rep's list: their own and unassigned leads, never a teammate's.
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) = 5 AND max(total_count) = 5 FROM search_leads('{"limit":50}')), 'rep sees pool and own leads');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM search_leads('{"q":"Spice Bakery"}')), 'admin''s lead is hidden');
SELECT pg_temp.ok((SELECT lead->'cleaned_shops'->>'shop_name' FROM search_leads('{"q":"bakery 280"}')) = 'Corner Bakery 280', 'search by name');
SELECT pg_temp.ok((SELECT count(*) FROM search_leads('{"q":"98470 00280"}')) = 1, 'search by phone digits');
SELECT pg_temp.ok((SELECT bool_and((lead->>'heat_score')::int >= 70) AND count(*) = 2 FROM search_leads('{"city":"kochi","heat_min":70}')), 'city and heat filters');
SELECT pg_temp.ok((SELECT (lead->>'heat_score')::int FROM search_leads('{"sort":"hottest","limit":1}')) = 90, 'hottest first');
SELECT pg_temp.ok((SELECT sum(n) FROM lead_counts('{}')) = (SELECT max(total_count) FROM search_leads('{}')), 'stage counts add up to the list total');

-- 2. Outcome logging rules.
SELECT pg_temp.fails($q$SELECT log_lead_outcome(pg_temp.id('w1'), 'call', 'no_answer')$q$, '22023', 'follow-up required');
SELECT pg_temp.fails($q$SELECT log_lead_outcome(pg_temp.id('w1'), 'call', 'no_answer', NULL, now() - interval '1 day')$q$, '22023', 'past follow-up refused');
SELECT pg_temp.fails($q$SELECT log_lead_outcome(pg_temp.id('w1'), 'call', 'not_interested', NULL, NULL, 'lost')$q$, '22023', 'lost needs a reason');
SELECT pg_temp.fails($q$SELECT log_lead_outcome(pg_temp.id('w1'), 'call', 'sent', NULL, now() + interval '1 day')$q$, '22023', 'outcome must match the channel');
SELECT pg_temp.fails($q$SELECT log_lead_outcome(pg_temp.id('w1'), 'sms', 'sent', NULL, now() + interval '1 day')$q$, '22023', 'unknown channel refused');
SELECT pg_temp.fails($q$SELECT log_lead_outcome(pg_temp.id('w5'), 'call', 'no_answer', NULL, now() + interval '1 day')$q$, '42501', 'cannot log on a teammate''s lead');

SELECT log_lead_outcome(pg_temp.id('w1'), 'call', 'no_answer', 'rang twice', now() + interval '1 day');
SELECT pg_temp.ok((SELECT status = 'contacted' AND assigned_to = auth.uid() AND last_outcome = 'call:no_answer'
                   AND next_follow_up_at IS NOT NULL FROM crm_leads WHERE id = pg_temp.id('w1')), 'call claims, contacts and sets the follow-up');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM lead_activity WHERE lead_id = pg_temp.id('w1') AND type = 'call' AND content = 'rang twice'), 'call is in the history');
SELECT pg_temp.ok((SELECT count(*) FROM search_leads('{"due":"week","owner":"me"}')) = 1, 'due this week filter');
SELECT log_lead_outcome(pg_temp.id('w1'), 'call', 'not_interested', NULL, NULL, 'lost', 'has_provider');
SELECT pg_temp.ok((SELECT status = 'lost' AND lost_reason = 'has_provider' AND next_follow_up_at IS NULL
                   AND closed_at IS NOT NULL FROM crm_leads WHERE id = pg_temp.id('w1')), 'lost records why and clears the follow-up');
SELECT pg_temp.fails($q$INSERT INTO lead_activity (lead_id, type, content) VALUES (pg_temp.id('w2'), 'call', 'fake')$q$, '42501', 'calls can only be written by the logger');
SELECT pg_temp.fails($q$UPDATE crm_leads SET status = 'lost' WHERE id = pg_temp.id('w6')$q$, '23514', 'direct lost without a reason refused');

-- 3. Saved pitches.
SELECT save_lead_pitch(pg_temp.id('w2'), 'Hello there', 'ml');
SELECT pg_temp.ok((SELECT pitch_script = 'Hello there' AND assigned_to = auth.uid() FROM crm_leads WHERE id = pg_temp.id('w2')), 'saving a pitch claims the lead');
SELECT pg_temp.fails($q$SELECT save_lead_pitch(pg_temp.id('w3'), 'x', 'fr')$q$, '22023', 'unknown language refused');
SELECT pg_temp.fails($q$SELECT save_lead_pitch(pg_temp.id('w5'), 'x', 'en')$q$, '42501', 'cannot save on a teammate''s lead');
RESET ROLE;

-- 4. Admin view, reopening and won value.
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
UPDATE crm_leads SET status = 'lost', lost_reason = 'other' WHERE id = pg_temp.id('w3');
UPDATE crm_leads SET status = 'interested' WHERE id = pg_temp.id('w3');
SELECT pg_temp.ok((SELECT lost_reason IS NULL AND closed_at IS NULL FROM crm_leads WHERE id = pg_temp.id('w3')), 'reopening clears the reason');
SELECT pg_temp.ok((SELECT lead->>'owner' FROM search_leads('{"q":"Shop w6"}')) = 'teammate', 'admin sees a rep''s lead as a teammate''s');
SELECT pg_temp.ok((SELECT lead->>'owner' FROM search_leads('{"q":"Spice Bakery"}')) = 'you', 'and their own as theirs');
SELECT log_lead_outcome(pg_temp.id('w3'), 'visit', 'met_interested', NULL, NULL, 'won', NULL, NULL, 25000);
SELECT pg_temp.ok((SELECT status = 'won' AND deal_value = 25000 FROM crm_leads WHERE id = pg_temp.id('w3')), 'won with a value');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.fails($q$SELECT * FROM search_leads('{}')$q$, '42501', 'anon cannot search');
RESET ROLE;

-- Filter suggestions follow the same visibility.
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT jsonb_path_query_array(lead_filter_options(), '$.cities[*].name')) = '["Kochi","Thrissur"]'::jsonb, 'city suggestions, once each');
SELECT pg_temp.ok((SELECT sum((c->>'n')::int) FROM jsonb_array_elements(lead_filter_options()->'niches') c)
                  = (SELECT count(*) FROM cleaned_shops), 'suggestion counts cover the visible shops only');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.fails($q$SELECT lead_filter_options()$q$, '42501', 'anon gets no suggestions');
RESET ROLE;

-- 5. Push subscriptions are private.
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT save_push_subscription('https://push.example/abc', 'p', 'a', 'test-agent');
SELECT pg_temp.ok((SELECT count(*) FROM push_subscriptions) = 1, 'rep sees their subscription');
SELECT pg_temp.fails($q$SELECT save_push_subscription('http://push.example/x', 'p', 'a')$q$, '22023', 'plain http endpoint refused');
SELECT pg_temp.become(:'adm');
SELECT pg_temp.ok((SELECT count(*) FROM push_subscriptions) = 0, 'not even admins see other people''s');
SELECT pg_temp.become(:'r1');
SELECT delete_push_subscription('https://push.example/abc');
SELECT pg_temp.ok((SELECT count(*) FROM push_subscriptions) = 0, 'unsubscribe removes it');
SELECT save_push_subscription('https://push.example/abc', 'p', 'a', 'test-agent');
RESET ROLE;

-- 6. Reminders and the 9 AM digest (all times fixed, in India time, today).
UPDATE crm_leads SET assigned_to = :'r1', status = 'contacted', lost_reason = NULL,
       next_follow_up_at = CASE place_id
           WHEN 'w1' THEN date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata' - interval '14 hours'
           WHEN 'w2' THEN (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') + interval '9 hours') AT TIME ZONE 'Asia/Kolkata'
           WHEN 'w4' THEN (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') + interval '18 hours') AT TIME ZONE 'Asia/Kolkata'
           ELSE (date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') + interval '34 hours') AT TIME ZONE 'Asia/Kolkata'
       END
WHERE place_id IN ('w1', 'w2', 'w4', 'w6');
CREATE TEMP TABLE clock AS SELECT date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AS day;
GRANT SELECT ON clock TO service_role;
SET LOCAL ROLE service_role;
SELECT pg_temp.ok((SELECT string_agg(shop_name, ',') FROM claim_due_reminders((SELECT (day + interval '9 hours 5 minutes') AT TIME ZONE 'Asia/Kolkata' FROM clock))) = 'Shop w2', 'the 9:00 follow-up reminds at 9:05');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM claim_due_reminders((SELECT (day + interval '9 hours 6 minutes') AT TIME ZONE 'Asia/Kolkata' FROM clock))), 'only once');
SELECT pg_temp.ok((SELECT string_agg(shop_name, ',') FROM claim_due_reminders((SELECT (day + interval '18 hours 5 minutes') AT TIME ZONE 'Asia/Kolkata' FROM clock))) = 'Shop w4', 'the 18:00 one reminds in the evening');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM claim_daily_digests((SELECT (day + interval '8 hours 30 minutes') AT TIME ZONE 'Asia/Kolkata' FROM clock))), 'no digest before 9');
SELECT pg_temp.ok((SELECT overdue = 1 AND today = 2 FROM claim_daily_digests((SELECT (day + interval '9 hours 10 minutes') AT TIME ZONE 'Asia/Kolkata' FROM clock)) WHERE user_id = :'r1'), 'digest counts overdue and today');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM claim_daily_digests((SELECT (day + interval '9 hours 20 minutes') AT TIME ZONE 'Asia/Kolkata' FROM clock))), 'one digest a day');
RESET ROLE;
