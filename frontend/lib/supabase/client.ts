import { createBrowserClient } from "@supabase/ssr";
import { createClient as createSupabaseClient, type SupabaseClient } from "@supabase/supabase-js";

/**
 * Browser-side Supabase client for client components.
 * Source: 05-Frontend-Architecture.md
 *
 * Optional proxy mode (NEXT_PUBLIC_SUPABASE_PROXY=true): some networks/ISPs
 * block `*.supabase.co`, which makes login fail with "Failed to fetch". In proxy
 * mode the browser talks to this app's own origin (`/supabase/*`, rewritten to
 * Supabase in next.config.ts) so only the app's domain is ever contacted.
 */
export function createClient() {
  const directUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!;
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!;

  if (
    process.env.NEXT_PUBLIC_SUPABASE_PROXY === "true" &&
    typeof window !== "undefined"
  ) {
    // The session cookie name is derived from the Supabase URL's hostname. Pin it
    // to the direct URL's name so the server (which talks to Supabase directly)
    // reads the same cookie the browser writes.
    const ref = new URL(directUrl).hostname.split(".")[0];
    return createBrowserClient(`${window.location.origin}/supabase`, anonKey, {
      cookieOptions: { name: `sb-${ref}-auth-token` },
    });
  }

  return createBrowserClient(directUrl, anonKey);
}

/**
 * Client for Realtime subscriptions.
 *
 * Proxy mode rewrites REST/auth through this app's origin, but Vercel rewrites
 * cannot carry WebSockets — so a realtime channel opened through the proxy fails
 * forever ("Reconnecting…"). In proxy mode we therefore open a separate,
 * realtime-only client that connects to Supabase directly and borrows the signed-in
 * user's JWT (so RLS still applies). Auth/data keep using the proxy. If the network
 * blocks supabase.co outright, the channel fails and callers fall back to polling.
 */
export function createRealtimeClient(): { client: SupabaseClient; dispose: () => void } {
  const main = createClient();
  if (
    process.env.NEXT_PUBLIC_SUPABASE_PROXY !== "true" ||
    typeof window === "undefined"
  ) {
    return { client: main, dispose: () => {} };
  }

  const client = createSupabaseClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } }
  );

  // Hand the realtime socket the user's access token, and keep it fresh.
  main.auth.getSession().then(({ data }) => {
    if (data.session) client.realtime.setAuth(data.session.access_token);
  });
  const { data: sub } = main.auth.onAuthStateChange((_event, session) => {
    client.realtime.setAuth(session?.access_token ?? null);
  });

  return {
    client,
    dispose: () => {
      sub.subscription.unsubscribe();
      client.removeAllChannels();
    },
  };
}
