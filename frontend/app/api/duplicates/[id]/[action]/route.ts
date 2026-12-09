import { getRouteUser, unauthorized } from "@/lib/auth/require-user";

const BACKEND_URL = process.env.BACKEND_URL || process.env.NEXT_PUBLIC_BACKEND_URL || "http://localhost:8000";
const BACKEND_API_KEY = process.env.BACKEND_API_KEY;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function json(body: unknown, status: number) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/** Admin review of a possible duplicate: keep (add as a lead) or discard. */
export async function POST(
  _request: Request,
  { params }: { params: Promise<{ id: string; action: string }> }
) {
  const { user } = await getRouteUser();
  if (!user) return unauthorized();
  if (user.app_metadata?.role !== "admin") {
    return json({ detail: "Admin access required." }, 403);
  }

  const { id, action } = await params;
  if (!UUID_RE.test(id) || (action !== "keep" && action !== "discard")) {
    return json({ detail: "Invalid request." }, 400);
  }
  if (!BACKEND_API_KEY) {
    return json({ detail: "Backend API key is not configured on the frontend server." }, 500);
  }

  try {
    const upstream = await fetch(`${BACKEND_URL}/api/duplicates/${id}/${action}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-API-Key": BACKEND_API_KEY },
      body: JSON.stringify({ reviewed_by: user.id }),
    });
    const text = await upstream.text();
    return new Response(text, {
      status: upstream.status,
      headers: { "Content-Type": upstream.headers.get("content-type") || "application/json" },
    });
  } catch {
    return json({ detail: "Failed to reach the backend." }, 502);
  }
}
