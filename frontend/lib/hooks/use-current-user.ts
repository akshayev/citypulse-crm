"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";

export type Role = "admin" | "sales_rep";

export interface CurrentUser {
  id: string;
  email: string | null;
  name: string | null;
  role: Role;
}

/**
 * The signed-in user (one shared query for the whole shell). The role comes
 * from `app_metadata`, which users cannot edit; it only gates UI — the server
 * and RLS remain the real enforcement.
 */
export function useCurrentUser() {
  const { data, isLoading } = useQuery<CurrentUser | null>({
    queryKey: ["current-user"],
    staleTime: 5 * 60 * 1000,
    queryFn: async () => {
      const { data } = await createClient().auth.getUser();
      const u = data?.user;
      if (!u) return null;
      return {
        id: u.id,
        email: u.email ?? null,
        name: (u.user_metadata?.full_name as string | undefined) || null,
        role: u.app_metadata?.role === "admin" ? "admin" : "sales_rep",
      };
    },
  });
  return { user: data ?? null, loading: isLoading };
}
