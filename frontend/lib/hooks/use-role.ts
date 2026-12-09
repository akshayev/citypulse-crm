"use client";

import { useCurrentUser, type Role } from "./use-current-user";

export type { Role };

/**
 * The signed-in user's role. `loading` is true until the session is read;
 * treat unknown as non-admin for UI gating. This only hides controls — the
 * server and RLS remain the real enforcement.
 */
export function useRole(): { role: Role | null; isAdmin: boolean; loading: boolean } {
  const { user, loading } = useCurrentUser();
  return { role: user?.role ?? null, isAdmin: user?.role === "admin", loading };
}
