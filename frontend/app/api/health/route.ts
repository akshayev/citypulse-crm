/**
 * Liveness + dependency probe for uptime monitors.
 *
 * Reports whether the Supabase Auth server is reachable. A free Supabase
 * project that was paused for inactivity loses its hostname, which makes every
 * login/signup fail with "Failed to fetch". Point an uptime monitor here to
 * notice that before users do.
 */
export const dynamic = "force-dynamic";

export async function GET() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;

  if (!url || !anonKey) {
    return Response.json(
      { status: "degraded", supabase: "not_configured" },
      { status: 503 }
    );
  }

  try {
    const res = await fetch(`${url.replace(/\/$/, "")}/auth/v1/health`, {
      headers: { apikey: anonKey },
      signal: AbortSignal.timeout(3000),
      cache: "no-store",
    });
    if (!res.ok) {
      return Response.json(
        { status: "degraded", supabase: `http_${res.status}` },
        { status: 503 }
      );
    }
    return Response.json({ status: "ok", supabase: "reachable" });
  } catch {
    return Response.json(
      {
        status: "degraded",
        supabase: "unreachable",
        hint: "The Supabase project may be paused or deleted. Restore it from the Supabase dashboard.",
      },
      { status: 503 }
    );
  }
}
