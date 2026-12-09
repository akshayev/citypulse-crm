-- B13: a Gemini quota unit was consumed even when the Gemini call failed.
--
-- gemini_quota_available(max): read-only "is there budget left today?" check. The pitch
--   route calls it as the signed-in user, then only counts a call (increment_gemini_calls)
--   after Gemini actually answered.
-- refund_gemini_call(): gives one unit back. Service role ONLY (the backend scorer uses it
--   when Gemini fails after reserving), so signed-in users cannot reset the shared quota.
CREATE OR REPLACE FUNCTION gemini_quota_available(max_calls integer)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT COALESCE((SELECT gemini_calls FROM daily_api_usage WHERE date = CURRENT_DATE), 0) < max_calls;
$$;

CREATE OR REPLACE FUNCTION refund_gemini_call()
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    UPDATE daily_api_usage SET gemini_calls = GREATEST(gemini_calls - 1, 0) WHERE date = CURRENT_DATE;
$$;

REVOKE ALL ON FUNCTION gemini_quota_available(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION gemini_quota_available(integer) TO authenticated, service_role;
REVOKE ALL ON FUNCTION refund_gemini_call() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION refund_gemini_call() TO service_role;
