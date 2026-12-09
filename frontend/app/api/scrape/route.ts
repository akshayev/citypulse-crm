import { getRouteUser, unauthorized } from "@/lib/auth/require-user";

const BACKEND_URL = process.env.BACKEND_URL || process.env.NEXT_PUBLIC_BACKEND_URL || "http://localhost:8000";
const BACKEND_API_KEY = process.env.BACKEND_API_KEY;

export async function POST(request: Request) {
  // Gate: only authenticated users may trigger scrapes (burns SerpApi/Gemini budget).
  const { user } = await getRouteUser();
  if (!user) return unauthorized();

  // Only admins may spend scrape/AI budget. Role lives in app_metadata, which
  // users cannot edit (user_metadata would be spoofable).
  if (user.app_metadata?.role !== "admin") {
    return new Response(JSON.stringify({ detail: "Admin access required." }), {
      status: 403,
      headers: { "Content-Type": "application/json" },
    });
  }

  if (!BACKEND_API_KEY) {
    return new Response(
      JSON.stringify({ detail: "Backend API key is not configured on the frontend server." }),
      { status: 500, headers: { "Content-Type": "application/json" } }
    );
  }

  try {
    const payload = await request.json();
    const upstream = await fetch(`${BACKEND_URL}/api/scrape`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-API-Key": BACKEND_API_KEY,
      },
      body: JSON.stringify(payload),
    });

    const text = await upstream.text();
    return new Response(text, {
      status: upstream.status,
      headers: { "Content-Type": upstream.headers.get("content-type") || "application/json" },
    });
  } catch {
    return new Response(
      JSON.stringify({ detail: "Failed to reach backend scrape service." }),
      { status: 502, headers: { "Content-Type": "application/json" } }
    );
  }
}
