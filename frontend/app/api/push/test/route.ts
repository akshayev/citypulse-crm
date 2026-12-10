import { getRouteUser, unauthorized } from "@/lib/auth/require-user";

const BACKEND_URL = process.env.BACKEND_URL || process.env.NEXT_PUBLIC_BACKEND_URL || "http://localhost:8000";
const BACKEND_API_KEY = process.env.BACKEND_API_KEY;

const json = (status: number, detail: string) =>
  new Response(JSON.stringify({ detail }), { status, headers: { "Content-Type": "application/json" } });

/** Send a test reminder to the signed-in user's own devices. */
export async function POST() {
  const { user } = await getRouteUser();
  if (!user) return unauthorized();
  if (!BACKEND_API_KEY) return json(500, "Backend API key is not configured on the frontend server.");

  try {
    const upstream = await fetch(`${BACKEND_URL}/api/push/test`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-API-Key": BACKEND_API_KEY },
      // Always the caller's own id, never one from the request.
      body: JSON.stringify({ user_id: user.id }),
    });
    return new Response(await upstream.text(), {
      status: upstream.status,
      headers: { "Content-Type": upstream.headers.get("content-type") || "application/json" },
    });
  } catch {
    return json(502, "Couldn't reach the reminder service. Try again in a minute.");
  }
}
