-- Do-Not-Contact, audit log, export, retention, erasure (Phase 9).

-- fixtures: four shops + leads, unassigned
INSERT INTO cleaned_shops (place_id, shop_name, phone, website, website_domain, address, city, niche, lat_lng, source)
VALUES ('t9_a', 'T9 Alpha Salon', '+91 98765 00001', 'https://alpha-t9.example/x', 'alpha-t9.example', '1 Road', 'Kochi', 'salons', point(76.2, 9.9), 'google_maps'),
       ('t9_b', 'T9 Beta Gym', '98765 00002', 'https://instagram.com/beta', NULL, '2 Road', 'Kochi', 'gyms', point(76.2, 9.9), 'google_maps'),
       ('t9_c', 'T9 Gamma Bakery', '98765 00003', NULL, NULL, '3 Road', 'Kochi', 'bakeries', point(76.2, 9.9), 'google_maps'),
       ('t9_d', 'T9 Delta Old', '98765 00004', 'https://delta-t9.example', 'delta-t9.example', '4 Road', 'Kochi', 'bakeries', point(76.2, 9.9), 'google_maps'),
       ('t9_e', 'T9 Echo Erase', '98765 00005', 'https://echo-t9.example', 'echo-t9.example', '5 Road', 'Kochi', 'gyms', point(76.2, 9.9), 'google_maps');
INSERT INTO crm_leads (id, place_id, status, heat_score, assigned_to) VALUES
 ('00000000-0000-0000-0009-00000000000a', 't9_a', 'new', 50, :'r1'), ('00000000-0000-0000-0009-00000000000b', 't9_b', 'new', 50, :'r1');
INSERT INTO crm_leads (id, place_id, status, heat_score) VALUES
 ('00000000-0000-0000-0009-00000000000c', 't9_c', 'new', 50), ('00000000-0000-0000-0009-00000000000d', 't9_d', 'new', 50),
 ('00000000-0000-0000-0009-00000000000e', 't9_e', 'new', 50);

-- 1. STOP -> DNC from the outcome logger (as a rep)
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT log_lead_outcome('00000000-0000-0000-0009-00000000000a', 'call', 'not_interested', 'said stop', NULL, 'lost', 'do_not_contact');
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM dnc_registry WHERE source_lead_id = '00000000-0000-0000-0009-00000000000a') = 3, 'outcome "asked not to be contacted" adds phone, domain, place');
SELECT pg_temp.ok((SELECT phone FROM dnc_registry WHERE source_lead_id = '00000000-0000-0000-0009-00000000000a' AND phone IS NOT NULL) = '9876500001', 'phone normalised like the cleaner');
SELECT pg_temp.ok((SELECT blocked_by FROM dnc_registry WHERE place_id = 't9_a') = :'r1', 'blocked_by = the rep');
SELECT pg_temp.ok((SELECT count(*) FROM audit_log WHERE action = 'dnc_add' AND details->>'place_id' = 't9_a' AND actor = :'r1') = 1, 'DNC additions audited with the actor');
SELECT pg_temp.ok((SELECT next_follow_up_at IS NULL FROM crm_leads WHERE id = '00000000-0000-0000-0009-00000000000a'), 'follow-up cleared');

-- 2. from a plain stage change; generic host never blocked
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
UPDATE crm_leads SET status = 'lost', lost_reason = 'do_not_contact', assigned_to = :'r1' WHERE id = '00000000-0000-0000-0009-00000000000b';
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM dnc_registry WHERE source_lead_id = '00000000-0000-0000-0009-00000000000b') = 2, 'stage change adds phone + place (instagram skipped)');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM dnc_registry WHERE website_domain = 'instagram.com'), 'instagram.com never on the list');
-- 3. other lost reasons don't
UPDATE crm_leads SET status = 'lost', lost_reason = 'not_interested' WHERE id = '00000000-0000-0000-0009-00000000000c';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM dnc_registry WHERE place_id = 't9_c'), 'other lost reasons don''t add to DNC');
-- 4. flags on cards / lead page
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT (lead_compliance('00000000-0000-0000-0009-00000000000a')->>'dnc')::boolean), 'lead page sees DNC');
SELECT pg_temp.ok((SELECT lead_compliance('00000000-0000-0000-0009-00000000000a')->>'dnc_reason') = 'Asked not to be contacted', 'DNC reason shown');
SELECT pg_temp.ok((SELECT (lead_compliance('00000000-0000-0000-0009-00000000000a')->>'recent_attempts')::int) = 1, 'attempt counted');
SELECT pg_temp.ok((SELECT lead_compliance('00000000-0000-0000-0009-00000000000a')->'run') = 'null'::jsonb, 'reps don''t get run details');
SELECT pg_temp.ok((SELECT (lead->>'dnc')::boolean FROM search_leads('{"q":"T9 Alpha","statuses":["lost"]}')), 'search card carries dnc');

-- 5. manual add + removal rules
SELECT pg_temp.ok(dnc_add('+91-98765-11111', NULL, 'Walk-in', 'Replied STOP on WhatsApp') = 1, 'rep adds a number by hand');
SELECT pg_temp.fails($q$SELECT dnc_add(NULL, 'https://www.instagram.com/someone')$q$, '22023', 'shared host refused with a message');
SELECT pg_temp.fails($q$SELECT dnc_add(NULL, NULL)$q$, '22023', 'empty refused');
SELECT pg_temp.fails($q$DELETE FROM dnc_registry WHERE phone = '9876511111'$q$, '42501', 'rep can''t delete directly');
SELECT pg_temp.fails(format('SELECT dnc_remove(%L, %L)', (SELECT id FROM dnc_registry WHERE phone = '9876511111'), 'mistake'), '42501', 'rep can''t remove');
SELECT pg_temp.ok((SELECT total FROM dnc_list('98765111', 50, 0) LIMIT 1) = 1, 'list search');
RESET ROLE;
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$DELETE FROM dnc_registry WHERE phone = '9876511111'$q$, '42501', 'even admin can''t delete directly');
SELECT pg_temp.fails(format('SELECT dnc_remove(%L, %L)', (SELECT id FROM dnc_registry WHERE phone = '9876511111'), ''), '22023', 'removal needs a reason');
SELECT dnc_remove((SELECT id FROM dnc_registry WHERE phone = '9876511111'), 'Added by mistake');
RESET ROLE;
SELECT pg_temp.ok((SELECT details->>'reason' FROM audit_log WHERE action = 'dnc_remove' ORDER BY id DESC LIMIT 1) = 'Added by mistake' AND (SELECT actor FROM audit_log WHERE action = 'dnc_remove' ORDER BY id DESC LIMIT 1) = :'adm', 'removal audited with reason + admin');

-- 6. audit log is append-only and admin-only
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$UPDATE audit_log SET action = 'x'$q$, '42501', 'admin can''t edit the audit log');
SELECT pg_temp.fails($q$DELETE FROM audit_log$q$, '42501', 'admin can''t delete the audit log');
SELECT pg_temp.ok((SELECT count(*) FROM audit_log) > 0, 'admin reads the audit log');
RESET ROLE;
SELECT pg_temp.fails($q$DELETE FROM audit_log$q$, '42501', 'not even the owner can delete (trigger)');
SET LOCAL ROLE service_role;
SELECT pg_temp.fails($q$DELETE FROM audit_log$q$, '42501', 'service role can''t delete');
RESET ROLE;
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM audit_log) = 0, 'reps see no audit rows');
SELECT pg_temp.fails($q$INSERT INTO audit_log (action) VALUES ('fake')$q$, '42501', 'nobody inserts directly');
SELECT pg_temp.fails($q$SELECT _audit('fake', NULL, NULL)$q$, '42501', 'users can''t call _audit');

-- 7. export
SELECT pg_temp.fails($q$SELECT export_leads('{}')$q$, '42501', 'reps can''t export');
RESET ROLE;
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok(jsonb_array_length(export_leads('{"q":"T9"}')) = 5, 'admin exports the filtered rows');
SELECT pg_temp.ok((SELECT (details->>'rows')::int = 5 AND details->'filters'->>'q' = 'T9' AND actor = :'adm' FROM audit_log WHERE action = 'export' ORDER BY id DESC LIMIT 1), 'export audited with rows + filters');
SELECT pg_temp.ok(jsonb_array_length(export_leads('{"q":"T9"}', 2)) = 2, 'limit honoured');
-- 8. settings
SELECT set_contact_cap(4, 10);
SELECT pg_temp.ok((SELECT contact_cap = 4 AND contact_window_days = 10 FROM team_settings), 'cap saved');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM audit_log WHERE action = 'settings_change' AND details ? 'contact_cap'), 'cap change audited');
SELECT set_leaderboard_visible(true);
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM audit_log WHERE action = 'settings_change' AND details ? 'leaderboard_visible'), 'leaderboard change audited');
SELECT pg_temp.fails($q$SELECT set_contact_cap(0, 7)$q$, '22023', 'bad cap refused');
SELECT assign_leads(ARRAY['00000000-0000-0000-0009-00000000000d','00000000-0000-0000-0009-00000000000e']::uuid[], :'r1');
SELECT pg_temp.ok((SELECT (details->>'count')::int FROM audit_log WHERE action = 'bulk_assign' ORDER BY id DESC LIMIT 1) = 2, 'bulk assign audited');
RESET ROLE;
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$SELECT set_contact_cap(5, 7)$q$, '42501', 'rep can''t change the cap');
SELECT pg_temp.fails($q$SELECT forget_business('00000000-0000-0000-0009-00000000000e', 'asked')$q$, '42501', 'rep can''t erase');
RESET ROLE;
-- team changes through the backend functions
SELECT member_set_role(:'adm', :'r2', 'admin');
SELECT pg_temp.ok((SELECT actor = :'adm' AND details->>'to' = 'admin' FROM audit_log WHERE action = 'role_change' ORDER BY id DESC LIMIT 1), 'role change audited with the acting admin');
SELECT member_deactivate(:'adm', :'r2', NULL);
SELECT pg_temp.ok((SELECT actor = :'adm' FROM audit_log WHERE action = 'member_deactivate' ORDER BY id DESC LIMIT 1), 'deactivation audited');

-- 9. erase request
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$SELECT forget_business('00000000-0000-0000-0009-00000000000e', '')$q$, '22023', 'erase needs a reason');
SELECT forget_business('00000000-0000-0000-0009-00000000000e', 'Owner emailed asking to be removed');
RESET ROLE;
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM crm_leads WHERE place_id = 't9_e') AND NOT EXISTS (SELECT 1 FROM cleaned_shops WHERE place_id = 't9_e'), 'lead and shop gone');
SELECT pg_temp.ok((SELECT count(*) FROM dnc_registry WHERE reason = 'Erasure request' AND (place_id = 't9_e' OR phone = '9876500005' OR website_domain = 'echo-t9.example')) = 3, 'suppression kept');
SELECT pg_temp.ok((SELECT details->>'shop_name' FROM audit_log WHERE action = 'forget_business' ORDER BY id DESC LIMIT 1) = 'T9 Echo Erase', 'erase audited');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM audit_log WHERE action = 'lead_delete' AND entity_id = '00000000-0000-0000-0009-00000000000e'), 'no duplicate lead_delete row');
DELETE FROM crm_leads WHERE id = '00000000-0000-0000-0009-00000000000c';
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM audit_log WHERE action = 'lead_delete' AND details->>'shop_name' = 'T9 Gamma Bakery'), 'plain delete audited');

-- 10. first-seen facts survive a re-scrape
CREATE TEMP TABLE fs AS SELECT first_seen_at FROM cleaned_shops WHERE place_id = 't9_d';
UPDATE cleaned_shops SET first_seen_at = now() + interval '1 day', source = 'manual', shop_name = 'T9 Delta Old (renamed)' WHERE place_id = 't9_d';
SELECT pg_temp.ok((SELECT c.first_seen_at = fs.first_seen_at AND source = 'google_maps' AND shop_name LIKE '%renamed%' FROM cleaned_shops c, fs WHERE place_id = 't9_d'), 'first seen + source kept, details refreshed');

-- 11. retention
INSERT INTO raw_scrapes (id, raw_data, city, niche, scraped_at) VALUES
 ('00000000-0000-0000-0009-0000000000f1', '{}', 'Kochi', 'gyms', now() - interval '100 days'),
 ('00000000-0000-0000-0009-0000000000f2', '{}', 'Kochi', 'gyms', now() - interval '10 days');
UPDATE cleaned_shops SET raw_scrape_id = '00000000-0000-0000-0009-0000000000f1' WHERE place_id = 't9_d';
UPDATE crm_leads SET status = 'lost', lost_reason = 'not_interested', lost_note = 'Owner Ramesh said no' WHERE id = '00000000-0000-0000-0009-00000000000d';
UPDATE crm_leads SET closed_at = now() - interval '13 months' WHERE id = '00000000-0000-0000-0009-00000000000d';
INSERT INTO lead_activity (lead_id, type, content, created_by) VALUES ('00000000-0000-0000-0009-00000000000d', 'note', 'Ramesh 98765 00004 private', :'adm');
UPDATE crm_leads SET closed_at = now() - interval '2 months' WHERE id = '00000000-0000-0000-0009-00000000000b';
SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$SELECT run_retention()$q$, '42501', 'users can''t run retention');
RESET ROLE;
SET LOCAL ROLE service_role;
CREATE TEMP TABLE ret_dry AS SELECT run_retention(true) AS v;
RESET ROLE;
SELECT pg_temp.ok((SELECT (v->>'raw_scrapes')::int >= 1 AND (v->>'leads_blanked')::int >= 1 FROM ret_dry), 'dry run counts');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM raw_scrapes WHERE id = '00000000-0000-0000-0009-0000000000f1'), 'dry run deletes nothing');
SET LOCAL ROLE service_role;
CREATE TEMP TABLE ret1 AS SELECT run_retention() AS v;
CREATE TEMP TABLE ret2 AS SELECT run_retention() AS v;
RESET ROLE;
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM raw_scrapes WHERE id = '00000000-0000-0000-0009-0000000000f1') AND EXISTS (SELECT 1 FROM raw_scrapes WHERE id = '00000000-0000-0000-0009-0000000000f2'), 'old raw deleted, recent kept');
SELECT pg_temp.ok((SELECT raw_scrape_id IS NULL AND phone IS NULL AND website IS NULL AND address IS NULL AND lat_lng IS NULL AND shop_name LIKE 'T9 Delta%' FROM cleaned_shops WHERE place_id = 't9_d'), 'year-old lost lead blanked, name kept');
SELECT pg_temp.ok((SELECT anonymised_at IS NOT NULL AND lost_note IS NULL AND lost_reason = 'not_interested' AND status = 'lost' FROM crm_leads WHERE id = '00000000-0000-0000-0009-00000000000d'), 'lead kept for analytics');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM lead_activity WHERE lead_id = '00000000-0000-0000-0009-00000000000d' AND content IS NOT NULL), 'notes blanked');
SELECT pg_temp.ok((SELECT phone IS NOT NULL FROM cleaned_shops WHERE place_id = 't9_b'), 'recently lost lead untouched');
SELECT pg_temp.ok((SELECT count(*) FROM dnc_registry WHERE source_lead_id = '00000000-0000-0000-0009-00000000000a') = 3, 'DNC untouched');
SELECT pg_temp.ok((SELECT (v->>'leads_blanked')::int = 0 AND (v->>'raw_scrapes')::int = 0 FROM ret2), 'second run finds nothing (idempotent)');
SELECT pg_temp.ok((SELECT retention_last_run IS NOT NULL FROM team_settings) AND (SELECT count(*) FROM audit_log WHERE action = 'retention_run') >= 2, 'run recorded');
SELECT pg_temp.ok((SELECT verdict FROM classify_scrape_candidates('[{"place_id":"t9_d","name":"x"}]')) = 'rejected', 're-scrape still treats the blanked lead as rejected');
-- 12. anon
SET LOCAL ROLE anon;
SELECT pg_temp.fails($q$SELECT * FROM audit_log$q$, '42501', 'anon can''t read the audit log');
SELECT pg_temp.fails($q$SELECT export_leads('{}')$q$, '42501', 'anon can''t export');
SELECT pg_temp.fails($q$SELECT dnc_add('9999999999', NULL)$q$, '42501', 'anon can''t add DNC');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Review fixes (20261218010000)
-- ---------------------------------------------------------------------------
RESET ROLE;
SELECT pg_temp.mk('rev', 'Kochi', 'salons', :'r1', 9.95, 76.28);
UPDATE cleaned_shops SET phone = '9812345678', first_seen_by = :'r3' WHERE place_id = 'rev';

SELECT pg_temp.ok(_norm_domain('https://shop.example?utm_source=gmaps') = 'shop.example', 'a query string is not part of the domain');
SELECT pg_temp.ok(_norm_domain('shop.example#top') = 'shop.example', 'a fragment is not part of the domain');
SELECT pg_temp.ok(_norm_domain('instagram.com?igsh=x') IS NULL, 'a shared host with a query is still refused');

INSERT INTO dnc_registry (phone, shop_name, reason) VALUES ('9812300000', 'Formatted', 'test');
SELECT pg_temp.become(:'r1');
SELECT pg_temp.ok((SELECT count(*) = 1 FROM dnc_list('98123 00000')), 'search with a space finds the number');
SELECT pg_temp.ok((SELECT count(*) = 1 FROM dnc_list('+91 98123-00000')), 'search with +91 finds the number');
SELECT pg_temp.ok((SELECT count(*) = 0 FROM dnc_list('Nobody 98123')), 'a name search is not turned into a number search');
SELECT pg_temp.ok((SELECT count(*) = 1 FROM map_leads() WHERE shop_name = (SELECT shop_name FROM cleaned_shops WHERE place_id = 'rev')
                    AND dnc IS FALSE AND recent_attempts = 0), 'map pins carry the flag and the count');
RESET ROLE;

UPDATE crm_leads SET status = 'lost', lost_reason = 'other', anonymised_at = now() WHERE place_id = 'rev';
UPDATE crm_leads SET status = 'contacted', lost_reason = NULL WHERE place_id = 'rev';
SELECT pg_temp.ok((SELECT anonymised_at IS NULL FROM crm_leads WHERE place_id = 'rev'), 'reopening clears the blanked mark');

UPDATE cleaned_shops SET first_seen_by = NULL WHERE place_id = 'rev';
SELECT pg_temp.ok((SELECT first_seen_by = :'r3' FROM cleaned_shops WHERE place_id = 'rev'), 'a re-scrape cannot clear who first found it');

SELECT set_config('citypulse.actor', :'r3', true);
SELECT _audit('export', 'leads', NULL, '{"rows":1}'::jsonb);
SELECT set_config('citypulse.actor', '', true);
DELETE FROM auth.users WHERE id = :'r3';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM profiles WHERE id = :'r3'), 'a person with audit entries can be deleted');
SELECT pg_temp.ok((SELECT first_seen_by IS NULL FROM cleaned_shops WHERE place_id = 'rev'), 'and their first-seen mark is cleared');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM audit_log WHERE actor = :'r3'), 'the audit log still says who it was');
