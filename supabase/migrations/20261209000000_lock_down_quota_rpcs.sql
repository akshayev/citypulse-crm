-- Security: the FinOps quota RPCs are SECURITY DEFINER and, by default, EXECUTE
-- is granted to PUBLIC/anon/authenticated. Any client could call them through
-- PostgREST and burn the shared daily quota. Only the backend (service role)
-- may call them. Also pin search_path on SECURITY DEFINER helpers.
REVOKE ALL ON FUNCTION increment_gemini_calls(integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION increment_scraper_runs(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION increment_gemini_calls(integer) TO service_role;
GRANT EXECUTE ON FUNCTION increment_scraper_runs(integer) TO service_role;

ALTER FUNCTION increment_gemini_calls(integer) SET search_path = public;
ALTER FUNCTION increment_scraper_runs(integer) SET search_path = public;
ALTER FUNCTION is_admin() SET search_path = public;
ALTER FUNCTION set_default_app_role() SET search_path = public;
