-- Security: the FinOps quota RPCs are SECURITY DEFINER and, by default, EXECUTE
-- is granted to PUBLIC/anon. Lock them down and pin search_path.
--
-- increment_scraper_runs: only the backend (service role) calls it.
-- increment_gemini_calls: the Next.js pitch route calls it as the signed-in
--   user, so `authenticated` keeps EXECUTE; anon/PUBLIC lose it. (Residual risk:
--   a signed-in user could burn the shared daily Gemini quota by calling it
--   directly; moving the call server-side with the service role would close it.)
REVOKE ALL ON FUNCTION increment_scraper_runs(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION increment_scraper_runs(integer) TO service_role;

REVOKE ALL ON FUNCTION increment_gemini_calls(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION increment_gemini_calls(integer) TO authenticated, service_role;

ALTER FUNCTION increment_gemini_calls(integer) SET search_path = public;
ALTER FUNCTION increment_scraper_runs(integer) SET search_path = public;
ALTER FUNCTION is_admin() SET search_path = public;
ALTER FUNCTION set_default_app_role() SET search_path = public;
