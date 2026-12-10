import { createClient } from "@/lib/supabase/server";

/**
 * Resolves the authenticated user (and the server Supabase client) for use in
 * route handlers. The proxy/AI routes are NOT covered by middleware, so each
 * one must gate access explicitly.
 */
export async function getRouteUser() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  return { user, supabase };
}

/**
 * The signed-in user and whether they are an active admin. Read from the
 * user's profiles row (what the database itself checks), not the token, so a
 * demoted or deactivated admin loses access straight away.
 */
export async function getRouteAdmin() {
  const { user, supabase } = await getRouteUser();
  if (!user) return { user: null, supabase, isAdmin: false };
  const { data } = await supabase.from("profiles").select("role, active").eq("id", user.id).maybeSingle();
  return { user, supabase, isAdmin: data?.role === "admin" && data.active === true };
}

/** Standard 403 response for non-admins. */
export function forbidden() {
  return new Response(JSON.stringify({ detail: "Admin access required." }), {
    status: 403,
    headers: { "Content-Type": "application/json" },
  });
}

/** Standard 401 response for unauthenticated route access. */
export function unauthorized() {
  return new Response(JSON.stringify({ error: "Authentication required." }), {
    status: 401,
    headers: { "Content-Type": "application/json" },
  });
}
