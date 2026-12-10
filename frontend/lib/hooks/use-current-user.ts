"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";

export type Role = "admin" | "sales_rep";

export interface CurrentUser {
  id: string;
  email: string | null;
  name: string | null;
  role: Role;
  /** False once an admin deactivates the account. */
  active: boolean;
}

/**
 * The signed-in user (one shared query for the whole shell). Role and status
 * come from the user's `profiles` row, the same place the database checks, so
 * a change shows up on the next refetch rather than at the next sign-in. This
 * only gates UI; row-level security is the real enforcement.
 */
export function useCurrentUser() {
  const { data, isLoading } = useQuery<CurrentUser | null>({
    queryKey: ["current-user"],
    staleTime: 60 * 1000,
    queryFn: async () => {
      const supabase = createClient();
      const { data } = await supabase.auth.getUser();
      const u = data?.user;
      if (!u) return null;
      const { data: profile, error } = await supabase
        .from("profiles")
        .select("full_name, role, active")
        .eq("id", u.id)
        .maybeSingle();
      const metaName = (u.user_metadata?.full_name as string | undefined) || null;
      if (error) {
        // Can't read the profile (offline?): fall back to the token, stay usable.
        return {
          id: u.id,
          email: u.email ?? null,
          name: metaName,
          role: u.app_metadata?.role === "admin" ? "admin" : "sales_rep",
          active: true,
        };
      }
      return {
        id: u.id,
        email: u.email ?? null,
        name: profile?.full_name || metaName,
        role: profile?.role === "admin" ? "admin" : "sales_rep",
        active: !!profile?.active,
      };
    },
  });
  return { user: data ?? null, loading: isLoading };
}
