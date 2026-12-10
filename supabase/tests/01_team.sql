-- Team: roles, claiming, assignment, auto-assign, deactivation (Phase 5).
SELECT pg_temp.mk('k1'), pg_temp.mk('k2'), pg_temp.mk('k3'), pg_temp.mk('k4'), pg_temp.mk('k5'),
       pg_temp.mk('t1', 'Thrissur');

-- 1. Roles come from profiles, not from the token.
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok(is_admin(), 'admin is admin');
SELECT pg_temp.ok((SELECT count(*) FROM list_team()) = 4, 'admin lists the team');
RESET ROLE;
-- r2 opened an invite link but never chose a password; r3 finished joining.
UPDATE auth.users SET email_confirmed_at = now(), invited_at = now() WHERE id IN (:'r2', :'r3');
UPDATE auth.users SET raw_user_meta_data = raw_user_meta_data || '{"password_set":true}' WHERE id = :'r3';
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT status FROM list_team() WHERE id = :'r2') = 'invited', 'no password yet = still invited');
SELECT pg_temp.ok((SELECT status FROM list_team() WHERE id = :'r3') = 'active', 'finished joining = active');
RESET ROLE;
UPDATE profiles SET role = 'sales_rep' WHERE id = :'adm';
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok(NOT is_admin(), 'demoted in profiles = not admin, same token');
RESET ROLE;
UPDATE profiles SET role = 'admin' WHERE id = :'adm';

-- 2. Rep column limits and admin-only functions.
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM profiles) = 4, 'rep sees teammate names');
SELECT pg_temp.fails($q$SELECT email FROM profiles$q$, '42501', 'rep cannot read emails');
SELECT pg_temp.fails($q$SELECT * FROM list_team()$q$, '42501', 'rep cannot list_team');
SELECT pg_temp.fails($q$SELECT assign_leads(ARRAY[pg_temp.id('k1')], auth.uid())$q$, '42501', 'rep cannot assign leads');
SELECT pg_temp.fails($q$SELECT update_member(auth.uid(), ARRAY['kochi'], 200)$q$, '42501', 'rep cannot update_member');
SELECT pg_temp.fails($q$SELECT member_set_role(auth.uid(), auth.uid(), 'admin')$q$, '42501', 'rep cannot call member_set_role');
SELECT pg_temp.fails($q$UPDATE profiles SET role = 'admin' WHERE id = auth.uid()$q$, '42501', 'rep cannot promote themselves');

-- 3. Claim and release.
SELECT claim_lead(pg_temp.id('k1'));
SELECT pg_temp.ok((SELECT assigned_to = auth.uid() AND assigned_via = 'claim' AND assigned_at IS NOT NULL
                   FROM crm_leads WHERE id = pg_temp.id('k1')), 'claim sets owner and how');
SELECT pg_temp.ok((SELECT count(*) FROM lead_activity WHERE lead_id = pg_temp.id('k1') AND type = 'assignment'
                   AND meta->>'via' = 'claim' AND created_by = auth.uid()) = 1, 'claim logged once');
SELECT claim_lead(pg_temp.id('k1')); -- idempotent
SELECT pg_temp.become(:'r2');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM crm_leads WHERE id = pg_temp.id('k1')), 'a teammate cannot see the claimed lead');
SELECT pg_temp.fails($q$SELECT claim_lead(pg_temp.id('k1'))$q$, 'P0001', 'second claim refused');
SELECT pg_temp.fails($q$SELECT release_lead(pg_temp.id('k1'))$q$, '42501', 'cannot release a teammate''s lead');
SELECT pg_temp.become(:'r1');
SELECT release_lead(pg_temp.id('k1'));
SELECT pg_temp.ok((SELECT assigned_to IS NULL AND assigned_via IS NULL FROM crm_leads WHERE id = pg_temp.id('k1')), 'release clears owner');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM lead_activity WHERE lead_id = pg_temp.id('k1') AND type = 'assignment'
                          AND meta->>'via' = 'release' AND NOT meta ? 'to' AND created_by = auth.uid()), 'release logged');

-- 4. Logging an outcome claims the lead.
SELECT log_lead_outcome(pg_temp.id('k2'), 'call', 'no_answer', NULL, now() + interval '1 day', NULL);
SELECT pg_temp.ok((SELECT assigned_to = auth.uid() AND assigned_via = 'claim' FROM crm_leads WHERE id = pg_temp.id('k2')), 'outcome claims the lead');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM lead_activity WHERE lead_id = pg_temp.id('k2') AND type = 'assignment' AND meta->>'via' = 'claim'), 'that claim is logged');
SELECT pg_temp.ok((SELECT (lead->>'owner_name') IS NULL AND lead->>'owner' = 'you'
                   FROM search_leads('{"owner":"me","limit":200}') WHERE lead->>'id' = pg_temp.id('k2')::text), 'card says it is yours');
SELECT pg_temp.ok(NOT (SELECT lead ? 'assignment_notified_at' FROM search_leads('{"limit":1}')), 'card hides internal columns');

-- 5. Admin bulk assignment and the notices.
RESET ROLE;
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok(assign_leads(ARRAY[pg_temp.id('k3'), pg_temp.id('k4')], :'r2') = 2, 'admin assigns two to rep 2');
SELECT pg_temp.ok((SELECT count(*) FROM crm_leads WHERE id IN (pg_temp.id('k3'), pg_temp.id('k4'))
                   AND assigned_via = 'admin' AND assignment_notified_at IS NULL) = 2, 'admin assignment awaits its notice');
SELECT pg_temp.ok((SELECT lead->>'owner_name' FROM search_leads(jsonb_build_object('owner', :'r2', 'limit', 50)) LIMIT 1) = 'Rep 2', 'filter by owner, with the name');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM lead_activity WHERE lead_id = pg_temp.id('k3') AND type = 'assignment'
                          AND created_by = auth.uid() AND meta->>'to' = :'r2' AND meta->>'via' = 'admin'), 'assignment logged with the admin');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT pg_temp.ok((SELECT lead_count FROM claim_new_assignments() WHERE user_id = :'r2') = 2, 'one notice for two leads');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM claim_new_assignments() WHERE user_id = :'r2'), 'notice only once');
RESET ROLE;

-- 6. Auto-assign on insert: rep 2 and rep 3 cover Kochi, two a day each.
UPDATE profiles SET cities = '{kochi}', daily_cap = 2 WHERE id IN (:'r2', :'r3');
INSERT INTO cleaned_shops (place_id, shop_name, city) SELECT 'auto' || g, 'Auto ' || g, 'Kochi' FROM generate_series(1, 5) g;
INSERT INTO crm_leads (place_id, heat_score, reasoning) SELECT 'auto' || g, 50, 'x' FROM generate_series(1, 5) g;
SELECT pg_temp.ok((SELECT count(*) FROM crm_leads WHERE place_id LIKE 'auto%' AND assigned_to = :'r2' AND assigned_via = 'auto') = 2, 'rep 2 got two');
SELECT pg_temp.ok((SELECT count(*) FROM crm_leads WHERE place_id LIKE 'auto%' AND assigned_to = :'r3') = 2, 'rep 3 got two');
SELECT pg_temp.ok((SELECT count(*) FROM crm_leads WHERE place_id LIKE 'auto%' AND assigned_to IS NULL) = 1, 'the fifth waits (daily limits)');
SELECT pg_temp.ok((SELECT count(*) FROM lead_activity a JOIN crm_leads l ON l.id = a.lead_id WHERE l.place_id LIKE 'auto%'
                   AND a.type = 'assignment' AND a.meta->>'via' = 'auto' AND a.meta->>'city' = 'Kochi') = 4, 'auto assignment logged with the city');
INSERT INTO crm_leads (place_id, heat_score, reasoning) SELECT 'auto' || g, 60, 'y' FROM generate_series(1, 5) g
ON CONFLICT (place_id) DO UPDATE SET heat_score = EXCLUDED.heat_score;
SELECT pg_temp.ok((SELECT count(*) FROM crm_leads WHERE place_id LIKE 'auto%' AND assigned_to IS NULL) = 1, 're-scoring keeps owners');

-- Handing out the pool: inactive reps, admins and reps without the city get nothing.
UPDATE profiles SET daily_cap = 10 WHERE id IN (:'r2', :'r3');
UPDATE profiles SET active = false WHERE id = :'r3';
UPDATE profiles SET cities = '{kochi}' WHERE id = :'adm';
CREATE TEMP TABLE pool AS SELECT id FROM crm_leads WHERE assigned_to IS NULL;
GRANT SELECT ON pool TO authenticated;
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok(auto_assign_pool(3) = 3, 'pool hands out three');
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FILTER (WHERE l.assigned_to = :'r2') = 3 AND count(*) = 3
                   FROM crm_leads l JOIN pool USING (id) WHERE l.assigned_to IS NOT NULL), 'all three to rep 2');
SELECT pg_temp.ok((SELECT bool_and(s.city = 'Kochi') FROM crm_leads l JOIN pool USING (id)
                   JOIN cleaned_shops s USING (place_id) WHERE l.assigned_to IS NOT NULL), 'only covered cities');

-- 7. A deactivated user sees nothing.
SELECT pg_temp.become(:'r3'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM crm_leads) = 0 AND (SELECT count(*) FROM lead_activity) = 0
                  AND (SELECT count(*) FROM cleaned_shops) = 0, 'no leads, history or shops');
SELECT pg_temp.ok((SELECT count(*) FROM profiles) = 1, 'only their own profile');
RESET ROLE;

-- 8. Team functions used by the backend.
SET LOCAL ROLE service_role;
SELECT pg_temp.fails(format('SELECT member_set_role(%L, %L, %L)', :'adm', :'adm', 'sales_rep'), '42501', 'admins cannot demote themselves');
SELECT pg_temp.fails(format('SELECT member_set_role(%L, %L, %L)', :'r1', :'r2', 'admin'), '42501', 'a rep cannot be the actor');
SELECT member_deactivate(:'adm', :'r2', :'r1') AS moved \gset
SELECT pg_temp.ok(:moved >= 4, 'deactivating moves open leads to rep 1');
SELECT pg_temp.ok((SELECT NOT active FROM profiles WHERE id = :'r2'), 'rep 2 is inactive');
SELECT pg_temp.ok((SELECT count(*) FROM lead_activity WHERE type = 'assignment' AND created_by = :'adm'
                   AND meta->>'to' = :'r1' AND meta->>'from' = :'r2') = :moved, 'moves logged with the admin');
SELECT member_reactivate(:'adm', :'r2');
SELECT member_setup(:'adm', :'r3', '  Asha  ', 'sales_rep', ARRAY[' Kochi', 'kochi', 'THRISSUR', ''], 300);
SELECT pg_temp.ok((SELECT full_name = 'Asha' AND cities = '{kochi,thrissur}' AND daily_cap = 200 AND active
                   FROM profiles WHERE id = :'r3'), 'setup tidies name, cities and limit');
RESET ROLE;
