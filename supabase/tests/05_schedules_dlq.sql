-- Scheduled scrapes and the retry queue (Phase 8).
SELECT pg_temp.mk('s1');   -- gives the city suggestions something to find

-- 1. next run (2026-12-10 is a Thursday = 4)
SELECT pg_temp.ok(_next_schedule_run('{4}', '09:00', pg_temp.ist('2026-12-10 08:00')) = pg_temp.ist('2026-12-10 09:00'), 'later today');
SELECT pg_temp.ok(_next_schedule_run('{4}', '09:00', pg_temp.ist('2026-12-10 09:00')) = pg_temp.ist('2026-12-17 09:00'), 'exactly now -> next week (strictly after)');
SELECT pg_temp.ok(_next_schedule_run('{1,3,5}', '09:00', pg_temp.ist('2026-12-10 10:00')) = pg_temp.ist('2026-12-11 09:00'), 'Thu after time -> Fri');
SELECT pg_temp.ok(_next_schedule_run('{1}', '09:00', pg_temp.ist('2026-12-13 20:00')) = pg_temp.ist('2026-12-14 09:00'), 'Sunday -> Monday');
SELECT pg_temp.ok(_next_schedule_run('{4}', '23:30', pg_temp.ist('2026-12-10 23:00')) = pg_temp.ist('2026-12-10 23:30'), 'India-time 23:30 same day');
SELECT pg_temp.ok(_next_schedule_run('{1,2,3,4,5,6,7}', '00:05', pg_temp.ist('2026-12-10 23:59')) = pg_temp.ist('2026-12-11 00:05'), 'every day past midnight IST');

-- 2. admin CRUD through RLS, rep locked out
SELECT pg_temp.become(:'adm'); SET LOCAL ROLE authenticated;
INSERT INTO scrape_schedules (city, niche, target, days, run_at) VALUES ('  Kochi  ', 'salons', 20, '{5,1,3,3}', '09:00:42');
SELECT pg_temp.ok((SELECT city = 'Kochi' AND days = '{1,3,5}' AND run_at = '09:00' AND created_by = :'adm' FROM scrape_schedules), 'row tidied; created_by = admin');
SELECT pg_temp.ok((SELECT next_run_at = _next_schedule_run('{1,3,5}', '09:00', now()) FROM scrape_schedules), 'next_run_at set on insert');
SELECT pg_temp.fails($q$INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('kochi', 'salons', '{1,3,5}', '09:00')$q$, '23505', 'same schedule twice refused');
SELECT pg_temp.fails($q$INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('Kochi', 'florists', '{1}', '09:00')$q$, '23514', 'unknown niche refused');
SELECT pg_temp.fails($q$INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('Kochi', 'gyms', '{8}', '09:00')$q$, '23514', 'bad weekday refused');
SELECT pg_temp.fails($q$INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('Kochi', 'gyms', '{}', '09:00')$q$, '23514', 'no days refused');
UPDATE scrape_schedules SET enabled = false;
SELECT pg_temp.ok((SELECT next_run_at IS NULL FROM scrape_schedules), 'turning off clears next run');
UPDATE scrape_schedules SET enabled = true, days = '{4}';
SELECT pg_temp.ok((SELECT next_run_at IS NOT NULL FROM scrape_schedules), 'turning on sets it again');
SELECT pg_temp.fails($q$UPDATE scrape_schedules SET last_status = 'done'$q$, '42501', 'admins can''t write run bookkeeping');
SELECT pg_temp.fails($q$SELECT * FROM claim_due_schedules()$q$, '42501', 'admins can''t claim (backend only)');
INSERT INTO scrape_schedules (city, niche, days, run_at)
SELECT 'City ' || g, 'gyms', '{1}', '10:00' FROM generate_series(1, 19) g;
SELECT pg_temp.fails($q$INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('One more', 'gyms', '{1}', '10:00')$q$, '22023', 'cap of 20 schedules');
SELECT pg_temp.ok((SELECT count(*) FROM scrape_city_suggestions()) > 0, 'admin gets city suggestions');
SELECT pg_temp.ok((SELECT scrape_progress('Kochi', 'salons') ? 'used_up'), 'admin gets scrape progress');
RESET ROLE;
SELECT pg_temp.become(:'r1'); SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((SELECT count(*) FROM scrape_schedules) = 0, 'rep sees no schedules');
SELECT pg_temp.fails($q$INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('X', 'gyms', '{1}', '10:00')$q$, '42501', 'rep can''t add a schedule');
SELECT pg_temp.fails($q$SELECT * FROM scrape_city_suggestions()$q$, '42501', 'rep gets no suggestions');
SELECT pg_temp.fails($q$SELECT scrape_progress('Kochi', 'salons')$q$, '42501', 'rep gets no progress');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.fails($q$SELECT * FROM scrape_schedules$q$, '42501', 'anon can''t read schedules');
RESET ROLE;

-- 3. claiming (as the backend, service_role)
DELETE FROM scrape_schedules WHERE city LIKE 'City %';
UPDATE scrape_schedules SET next_run_at = now() - interval '1 minute' WHERE city = 'Kochi';
INSERT INTO scrape_schedules (city, niche, days, run_at) VALUES ('Late town', 'gyms', '{1}', '10:00'), ('Off town', 'gyms', '{1}', '10:00');
UPDATE scrape_schedules SET next_run_at = now() - interval '7 hours' WHERE city = 'Late town';
UPDATE scrape_schedules SET enabled = false WHERE city = 'Off town';
UPDATE scrape_schedules SET next_run_at = now() - interval '1 hour' WHERE city = 'Off town'; -- stale value; still off
SET LOCAL ROLE service_role;
CREATE TEMP TABLE c1 AS SELECT * FROM claim_due_schedules();
CREATE TEMP TABLE c2 AS SELECT * FROM claim_due_schedules();
RESET ROLE;
SELECT pg_temp.ok((SELECT count(*) FROM c1) = 2, 'two due schedules claimed');
SELECT pg_temp.ok((SELECT count(*) FROM c2) = 0, 'a second claim gets nothing');
SELECT pg_temp.ok((SELECT NOT missed FROM c1 WHERE city = 'Kochi') AND (SELECT missed FROM c1 WHERE city = 'Late town'), 'missed only when > 6 h late');
SELECT pg_temp.ok((SELECT bool_and(next_run_at > now()) FROM scrape_schedules WHERE city IN ('Kochi', 'Late town')), 'next run moved into the future');
SELECT pg_temp.ok((SELECT count(*) FROM c1 WHERE city = 'Off town') = 0, 'disabled schedules are never claimed');

-- 4. DLQ claim and failure bookkeeping
DELETE FROM dlq_tasks;
INSERT INTO dlq_tasks (task_id, task_type, payload, error_message, retry_count, max_retries, next_retry_at, status, locked_until) VALUES
 ('00000000-0000-0000-0000-000000000001', 'clean', '{}', 'x', 0, 3, now() - interval '1 minute', 'pending', NULL),
 ('00000000-0000-0000-0000-000000000002', 'clean', '{}', 'x', 0, 3, now() + interval '1 hour', 'pending', NULL),
 ('00000000-0000-0000-0000-000000000003', 'clean', '{}', 'x', 1, 3, now() - interval '1 hour', 'retrying', now() - interval '1 minute'),
 ('00000000-0000-0000-0000-000000000004', 'clean', '{}', 'x', 1, 3, now() - interval '1 hour', 'retrying', now() + interval '10 minutes');
SET LOCAL ROLE service_role;
CREATE TEMP TABLE d1 AS SELECT * FROM claim_dlq_tasks();
CREATE TEMP TABLE d2 AS SELECT * FROM claim_dlq_tasks();
RESET ROLE;
SELECT pg_temp.ok((SELECT string_agg(right(task_id::text, 1), ',' ORDER BY task_id) FROM d1) = '1,3', 'claims the due task and the expired lease only');
SELECT pg_temp.ok((SELECT count(*) FROM d2) = 0, 'leased tasks aren''t handed out twice');
SELECT pg_temp.ok((SELECT bool_and(locked_until > now()) FROM dlq_tasks WHERE right(task_id::text, 1) IN ('1','3')), 'lease set');
SET LOCAL ROLE service_role;
SELECT pg_temp.ok(dlq_fail_retry('00000000-0000-0000-0000-000000000001', 'boom') = 'pending', 'first failure -> pending');
SELECT pg_temp.ok(dlq_fail_retry('00000000-0000-0000-0000-000000000003', 'boom') = 'pending', 'second failure -> pending');
SELECT pg_temp.ok(dlq_fail_retry('00000000-0000-0000-0000-000000000003', 'boom') = 'failed', 'third failure -> failed (max 3)');
RESET ROLE;
SELECT pg_temp.ok((SELECT retry_count = 1 AND next_retry_at BETWEEN now() + interval '55 seconds' AND now() + interval '65 seconds' AND locked_until IS NULL FROM dlq_tasks WHERE task_id = '00000000-0000-0000-0000-000000000001'), 'backoff 60 s after first failure, lease released');
SET LOCAL ROLE authenticated;
SELECT pg_temp.fails($q$SELECT * FROM claim_dlq_tasks()$q$, '42501', 'users can''t claim DLQ tasks');
RESET ROLE;
