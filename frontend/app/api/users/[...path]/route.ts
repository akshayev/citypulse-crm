import { forbidden, getRouteAdmin, unauthorized } from "@/lib/auth/require-user";

const BACKEND_URL = process.env.BACKEND_URL || process.env.NEXT_PUBLIC_BACKEND_URL || "http://localhost:8000";
const BACKEND_API_KEY = process.env.BACKEND_API_KEY;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MEMBER_ACTIONS = new Set(["link", "role", "deactivate", "reactivate"]);

function json(body: unknown, status: number) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/**
 * Team management, admins only:
 *   POST /api/users/invite
 *   POST /api/users/<id>/link | role | deactivate | reactivate
 * The signed-in admin is sent as acting_user_id (never taken from the body);
 * the backend checks again that they are an active admin.
 */
export async function POST(request: Request, { params }: { params: Promise<{ path: string[] }> }) {
  const { user, isAdmin } = await getRouteAdmin();
  if (!user) return unauthorized();
  if (!isAdmin) return forbidden();

  const { path } = await params;
  const valid =
    (path.length === 1 && path[0] === "invite") ||
    (path.length === 2 && UUID_RE.test(path[0]) && MEMBER_ACTIONS.has(path[1]));
  if (!valid) return json({ detail: "Not found." }, 404);
  if (!BACKEND_API_KEY) {
    return json({ detail: "Backend API key is not configured on the frontend server." }, 500);
  }

  let body: Record<string, unknown> = {};
  try {
    const parsed = await request.json();
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) body = parsed;
  } catch {
    // no body is fine for link / reactivate
  }

  try {
    const upstream = await fetch(`${BACKEND_URL}/api/users/${path.join("/")}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-API-Key": BACKEND_API_KEY },
      body: JSON.stringify({ ...body, acting_user_id: user.id }),
    });
    const text = await upstream.text();
    return new Response(text, {
      status: upstream.status,
      headers: { "Content-Type": upstream.headers.get("content-type") || "application/json" },
    });
  } catch {
    return json({ detail: "Couldn't reach the server. It may be waking up; try again in a minute." }, 502);
  }
}
