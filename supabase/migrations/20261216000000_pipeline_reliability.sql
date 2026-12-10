-- Phase 8: pipeline reliability and scheduled scrapes.
--
--   * scrape_schedules: an admin picks city, niche, size, weekdays and a time
--     (India time). The backend's scheduler claims due rows every minute with
--     claim_due_schedules(), which advances next_run_at in the same statement,
--     so a schedule never runs twice.
--   * pipeline_runs.trigger / schedule_id: manual, schedule or retry.
--   * DLQ: claim_dlq_tasks() hands each due task to exactly one worker with a
--     lease (a crashed worker's task is picked up again when the lease ends);
--     dlq_fail_retry() books a failed retry in one statement.
--   * scrape_city_suggestions() / scrape_progress(): known cities for the
--     scrape form, and how much of a city + niche is still unsearched.

-- ---------------------------------------------------------------------------
-- 1. Next run time
-- ---------------------------------------------------------------------------

-- The first moment strictly after p_after that falls on one of p_days (ISO
-- weekdays, 1 = Monday) at p_time, India time.
CREATE OR REPLACE FUNCTION _next_schedule_run(p_days smallint[], p_time time, p_after timestamptz)
RETURNS timestamptz
LANGUAGE sql
STABLE
SET search_path = public
AS $$
    SELECT min(((d::date + p_time)::timestamp) AT TIME ZONE 'Asia/Kolkata')
    FROM generate_series((p_after AT TIME ZONE 'Asia/Kolkata')::date,
                         (p_after AT TIME ZONE 'Asia/Kolkata')::date + 7,
                         interval '1 day') d
    WHERE extract(isodow FROM d)::smallint = ANY (p_days)
      AND ((d::date + p_time)::timestamp) AT TIME ZONE 'Asia/Kolkata' > p_after
$$;

-- ---------------------------------------------------------------------------
-- 2. scrape_schedules
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS scrape_schedules (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    city         text NOT NULL CHECK (char_length(btrim(city)) BETWEEN 1 AND 120),
    niche        text NOT NULL CHECK (niche IN (
                     'restaurants', 'salons', 'gyms', 'dental clinics', 'real estate agents',
                     'plumbers', 'electricians', 'auto repair', 'pet stores',
                     'photography studios', 'tutoring centers', 'yoga studios', 'bakeries',
                     'laundry services', 'car wash')),
    target       integer NOT NULL DEFAULT 20 CHECK (target IN (10, 20, 40, 60)),
    days         smallint[] NOT NULL,
    run_at       time NOT NULL,
    enabled      boolean NOT NULL DEFAULT true,
    next_run_at  timestamptz,
    last_run_at  timestamptz,
    last_run_id  uuid REFERENCES pipeline_runs(id) ON DELETE SET NULL,
    last_status  text,
    created_by   uuid REFERENCES profiles(id) ON DELETE SET NULL DEFAULT auth.uid(),
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT scrape_schedules_days_valid CHECK (
        cardinality(days) BETWEEN 1 AND 7
        AND days <@ ARRAY[1, 2, 3, 4, 5, 6, 7]::smallint[]
    )
);

CREATE INDEX IF NOT EXISTS idx_scrape_schedules_due
    ON scrape_schedules (next_run_at) WHERE enabled;

-- Same city, niche, days and time twice is a mistake.
CREATE UNIQUE INDEX IF NOT EXISTS uq_scrape_schedules_same
    ON scrape_schedules (lower(btrim(city)), niche, run_at, days);

-- Tidy the row, enforce the cap and keep next_run_at in step.
CREATE OR REPLACE FUNCTION _scrape_schedules_before()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
    NEW.city := regexp_replace(btrim(NEW.city), '\s+', ' ', 'g');
    NEW.days := ARRAY(SELECT DISTINCT unnest(NEW.days) ORDER BY 1);
    NEW.run_at := date_trunc('minute', NEW.run_at);
    NEW.updated_at := now();

    IF TG_OP = 'INSERT' THEN
        IF (SELECT count(*) FROM scrape_schedules) >= 20 THEN
            RAISE EXCEPTION 'You can have at most 20 scheduled scrapes.' USING ERRCODE = '22023';
        END IF;
    END IF;

    IF TG_OP = 'INSERT'
       OR NEW.days IS DISTINCT FROM OLD.days
       OR NEW.run_at IS DISTINCT FROM OLD.run_at
       OR NEW.enabled IS DISTINCT FROM OLD.enabled THEN
        NEW.next_run_at := CASE WHEN NEW.enabled
                                THEN _next_schedule_run(NEW.days, NEW.run_at, now()) END;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_scrape_schedules_before ON scrape_schedules;
CREATE TRIGGER trg_scrape_schedules_before
    BEFORE INSERT OR UPDATE ON scrape_schedules
    FOR EACH ROW EXECUTE FUNCTION _scrape_schedules_before();

ALTER TABLE scrape_schedules ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS scrape_schedules_admin ON scrape_schedules;
CREATE POLICY scrape_schedules_admin ON scrape_schedules
    FOR ALL TO authenticated
    USING ((SELECT is_admin()))
    WITH CHECK ((SELECT is_admin()));

REVOKE ALL ON scrape_schedules FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON scrape_schedules TO authenticated;
-- Admins edit what the schedule is; the run bookkeeping is the backend's.
GRANT UPDATE (city, niche, target, days, run_at, enabled) ON scrape_schedules TO authenticated;
GRANT ALL ON scrape_schedules TO service_role;

-- ---------------------------------------------------------------------------
-- 3. pipeline_runs: what started the run
-- ---------------------------------------------------------------------------
ALTER TABLE pipeline_runs
    ADD COLUMN IF NOT EXISTS trigger text NOT NULL DEFAULT 'manual',
    ADD COLUMN IF NOT EXISTS schedule_id uuid REFERENCES scrape_schedules(id) ON DELETE SET NULL;
ALTER TABLE pipeline_runs DROP CONSTRAINT IF EXISTS pipeline_runs_trigger_valid;
ALTER TABLE pipeline_runs ADD CONSTRAINT pipeline_runs_trigger_valid
    CHECK (trigger IN ('manual', 'schedule', 'retry'));
CREATE INDEX IF NOT EXISTS idx_pipeline_runs_schedule ON pipeline_runs (schedule_id, started_at DESC);

-- ---------------------------------------------------------------------------
-- 4. claim_due_schedules — backend only
-- ---------------------------------------------------------------------------
-- Takes the enabled schedules that are due, moves each one's next_run_at on
-- (in the same statement, so no other worker can take it), and returns them
-- with the time they were due. missed = due more than 6 hours ago (the backend
-- was asleep): the worker records a skip instead of running late.
CREATE OR REPLACE FUNCTION claim_due_schedules(p_limit integer DEFAULT 5)
RETURNS TABLE (
    id uuid, city text, niche text, target integer, created_by uuid,
    due_at timestamptz, next_run_at timestamptz, missed boolean
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    WITH due AS (
        SELECT s.id, s.next_run_at AS due_at
        FROM scrape_schedules s
        WHERE s.enabled AND s.next_run_at <= now()
        ORDER BY s.next_run_at
        LIMIT greatest(1, least(p_limit, 50))
        FOR UPDATE SKIP LOCKED
    ), moved AS (
        UPDATE scrape_schedules s
        SET next_run_at = _next_schedule_run(s.days, s.run_at, now()),
            last_run_at = now()
        FROM due
        WHERE s.id = due.id
        RETURNING s.id, s.city, s.niche, s.target, s.created_by, due.due_at, s.next_run_at
    )
    SELECT m.id, m.city, m.niche, m.target, m.created_by, m.due_at, m.next_run_at,
           (now() - m.due_at) > interval '6 hours'
    FROM moved m
$$;

-- ---------------------------------------------------------------------------
-- 5. DLQ: atomic claim with a lease, atomic failure bookkeeping
-- ---------------------------------------------------------------------------
ALTER TABLE dlq_tasks ADD COLUMN IF NOT EXISTS locked_until timestamptz;
CREATE INDEX IF NOT EXISTS idx_dlq_tasks_due ON dlq_tasks (status, next_retry_at);

CREATE OR REPLACE FUNCTION claim_dlq_tasks(p_limit integer DEFAULT 10, p_lease interval DEFAULT interval '15 minutes')
RETURNS SETOF dlq_tasks
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    WITH picked AS (
        SELECT t.task_id
        FROM dlq_tasks t
        WHERE (t.status = 'pending' AND t.next_retry_at <= now())
           OR (t.status = 'retrying' AND (t.locked_until IS NULL OR t.locked_until < now()))
        ORDER BY t.next_retry_at
        LIMIT greatest(1, least(p_limit, 100))
        FOR UPDATE SKIP LOCKED
    )
    UPDATE dlq_tasks t
    SET status = 'retrying', locked_until = now() + p_lease, updated_at = now()
    FROM picked
    WHERE t.task_id = picked.task_id
    RETURNING t.*
$$;

-- One failed retry: count it, then either schedule the next try (30s * 2^n)
-- or give up at max_retries. Returns the new status.
CREATE OR REPLACE FUNCTION dlq_fail_retry(p_task uuid, p_error text)
RETURNS text
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    UPDATE dlq_tasks t
    SET retry_count = t.retry_count + 1,
        status = CASE WHEN t.retry_count + 1 >= t.max_retries THEN 'failed' ELSE 'pending' END,
        next_retry_at = now() + make_interval(secs => 30 * power(2, t.retry_count + 1)),
        error_message = left(coalesce(p_error, 'Unknown error'), 2000),
        locked_until = NULL,
        updated_at = now()
    WHERE t.task_id = p_task
    RETURNING t.status
$$;

-- ---------------------------------------------------------------------------
-- 6. Scrape form helpers (admins)
-- ---------------------------------------------------------------------------

-- Cities we know: from leads, the area lists and teammates' cities.
CREATE OR REPLACE FUNCTION scrape_city_suggestions()
RETURNS TABLE (city text, leads bigint)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can scrape.' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    WITH names AS (
        SELECT lower(regexp_replace(btrim(s.city), '\s+', ' ', 'g')) AS norm, btrim(s.city) AS shown
        FROM cleaned_shops s WHERE nullif(btrim(s.city), '') IS NOT NULL
        UNION ALL
        SELECT a.city_norm, NULL FROM city_areas a
        UNION ALL
        SELECT lower(btrim(c)), NULL FROM profiles p, unnest(p.cities) c WHERE nullif(btrim(c), '') IS NOT NULL
    ), shown AS (
        SELECT n.norm,
               coalesce(mode() WITHIN GROUP (ORDER BY n.shown), initcap(n.norm)) AS shown
        FROM names n GROUP BY n.norm
    )
    SELECT sh.shown,
           (SELECT count(*) FROM crm_leads l JOIN cleaned_shops s ON s.place_id = l.place_id
            WHERE lower(regexp_replace(btrim(s.city), '\s+', ' ', 'g')) = sh.norm)
    FROM shown sh
    ORDER BY 2 DESC, 1
    LIMIT 200;
END;
$$;

-- How much of a city + niche has been searched (cursor state).
CREATE OR REPLACE FUNCTION scrape_progress(p_city text, p_niche text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_norm text := lower(regexp_replace(btrim(coalesce(p_city, '')), '\s+', ' ', 'g'));
    v_whole scrape_cursors%ROWTYPE;
    v_areas integer;
    v_areas_done integer;
BEGIN
    IF NOT is_admin() THEN
        RAISE EXCEPTION 'Only admins can scrape.' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_whole FROM scrape_cursors c
    WHERE c.city_norm = v_norm AND c.niche = p_niche AND coalesce(c.area, '') = '';
    SELECT count(*) INTO v_areas FROM city_areas a WHERE a.city_norm = v_norm;
    SELECT count(*) INTO v_areas_done FROM scrape_cursors c
    WHERE c.city_norm = v_norm AND c.niche = p_niche AND coalesce(c.area, '') <> '' AND c.exhausted;

    RETURN jsonb_build_object(
        'searched', v_whole.id IS NOT NULL,
        'city_exhausted', coalesce(v_whole.exhausted, false),
        'areas', v_areas,
        'areas_done', v_areas_done,
        'used_up', coalesce(v_whole.exhausted, false) AND v_areas > 0 AND v_areas_done >= v_areas,
        'pages_fetched', coalesce(v_whole.pages_fetched, 0)
            + coalesce((SELECT sum(c.pages_fetched) FROM scrape_cursors c
                        WHERE c.city_norm = v_norm AND c.niche = p_niche AND coalesce(c.area, '') <> ''), 0),
        'last_run_at', (SELECT max(c.last_run_at) FROM scrape_cursors c
                        WHERE c.city_norm = v_norm AND c.niche = p_niche)
    );
END;
$$;

-- ---------------------------------------------------------------------------
-- 7. Grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION _next_schedule_run(smallint[], time, timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION _scrape_schedules_before() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION claim_due_schedules(integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION claim_dlq_tasks(integer, interval) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION dlq_fail_retry(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION scrape_city_suggestions() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION scrape_progress(text, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION _next_schedule_run(smallint[], time, timestamptz) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION claim_due_schedules(integer) TO service_role;
GRANT EXECUTE ON FUNCTION claim_dlq_tasks(integer, interval) TO service_role;
GRANT EXECUTE ON FUNCTION dlq_fail_retry(uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION scrape_city_suggestions() TO authenticated;
GRANT EXECUTE ON FUNCTION scrape_progress(text, text) TO authenticated;
