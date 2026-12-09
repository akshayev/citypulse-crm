import { createBrowserClient } from "@supabase/ssr";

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
