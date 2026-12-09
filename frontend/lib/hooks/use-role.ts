"use client";

import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";

export type Role = "admin" | "sales_rep";

/**
 * The signed-in user's role from `app_metadata` (server-set, not user-editable).
 * `loading` is true until the session is read; treat unknown as non-admin for UI gating.
 * This only hides controls — the server and RLS remain the real enforcement.
 */
export function useRole(): { role: Role | null; isAdmin: boolean; loading: boolean } {
  const [role, setRole] = useState<Role | null>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let alive = true;
    createClient()
      .auth.getUser()
      .then(({ data }) => {
        if (!alive) return;
        const r = data?.user?.app_metadata?.role;
        setRole(r === "admin" ? "admin" : data?.user ? "sales_rep" : null);
        setLoading(false);
      });
    return () => {
      alive = false;
    };
  }, []);

  return { role, isAdmin: role === "admin", loading };
}
