"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import type { Role } from "@/lib/hooks/use-current-user";

export interface Teammate {
  id: string;
  full_name: string | null;
  role: Role;
  active: boolean;
}

/** Everyone's name and role (visible to the whole team). Key: ["team"]. */
export function useTeam() {
  return useQuery<Teammate[]>({
    queryKey: ["team"],
    staleTime: 5 * 60 * 1000,
    queryFn: async () => {
      const { data, error } = await createClient()
        .from("profiles")
        .select("id, full_name, role, active")
        .order("full_name", { ascending: true, nullsFirst: false });
      if (error) throw error;
      return (data ?? []) as Teammate[];
    },
  });
}

/** id → display name, for history entries and owners. */
export function useTeamNames() {
  const { data } = useTeam();
  const map = new Map<string, string>();
  for (const t of data ?? []) map.set(t.id, displayName(t));
  return map;
}

export function displayName(t: { full_name: string | null } | null | undefined, fallback = "A teammate") {
  return t?.full_name?.trim() || fallback;
}

/** Two letters for an avatar: "Asha Menon" → "AM", "ravi" → "RA". */
export function initials(name: string | null | undefined) {
  const parts = (name ?? "").trim().split(/\s+/).filter(Boolean);
  if (parts.length === 0) return "?";
  if (parts.length === 1) return parts[0].slice(0, 2).toUpperCase();
  return (parts[0][0] + parts[parts.length - 1][0]).toUpperCase();
}

export type MemberStatus = "active" | "invited" | "deactivated";

export interface TeamMember extends Teammate {
  email: string;
  cities: string[];
  daily_cap: number;
  status: MemberStatus;
  invited_at: string | null;
  last_sign_in_at: string | null;
  created_at: string;
  open_leads: number;
  auto_today: number;
  won_this_month: number;
}

/** The Users page table (admins only). Key: ["team", "admin"]. */
export function useTeamAdmin(enabled: boolean) {
  return useQuery<TeamMember[]>({
    queryKey: ["team", "admin"],
    enabled,
    queryFn: async () => {
      const { data, error } = await createClient().rpc("list_team");
      if (error) throw new Error(error.message);
      return (data ?? []) as TeamMember[];
    },
  });
}

export interface TeamOption {
  id: string;
  label: string;
  active: boolean;
  isMe: boolean;
}

/**
 * People to pick from (owner select, assign menu, owner filter). Admins see
 * emails, so someone without a name is shown by email instead of "A teammate".
 */
export function useTeamOptions(meId: string | undefined, isAdmin: boolean): TeamOption[] {
  const { data: team = [] } = useTeam();
  const { data: admin } = useTeamAdmin(isAdmin);
  const emails = new Map((admin ?? []).map((m) => [m.id, m.email]));
  return team.map((t) => ({
    id: t.id,
    label: t.full_name?.trim() || emails.get(t.id) || (t.role === "admin" ? "An admin" : "A teammate"),
    active: t.active,
    isMe: t.id === meId,
  }));
}
