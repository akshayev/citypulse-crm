"use client";

import { createClient } from "@/lib/supabase/client";
import type { Role } from "@/lib/hooks/use-current-user";

async function post<T>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  let res: Response;
  try {
    res = await fetch(`/api/users/${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
  } catch {
    throw new Error("Couldn't reach CityPulse. Check your connection.");
  }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const detail = (data as { detail?: unknown }).detail;
    throw new Error(
      typeof detail === "string"
        ? detail
        : res.status === 422
          ? "Check the details and try again."
          : "Something went wrong. Try again."
    );
  }
  return data as T;
}

export interface InviteInput {
  email: string;
  full_name: string;
  role: Role;
  cities: string[];
  daily_cap: number;
}

/** link is set only when the email could not be sent. */
export const inviteMember = (input: InviteInput) =>
  post<{ user_id: string; email_sent: boolean; link?: string }>("invite", { ...input });

export const copyInviteLink = (userId: string) => post<{ link: string }>(`${userId}/link`);

export const setMemberRole = (userId: string, role: Role) => post<{ role: Role }>(`${userId}/role`, { role });

export const deactivateMember = (userId: string, reassignTo: string | null) =>
  post<{ moved: number }>(`${userId}/deactivate`, { reassign_to: reassignTo });

export const reactivateMember = (userId: string) => post<{ active: boolean }>(`${userId}/reactivate`);

/** Cities and daily auto-assign limit (database call, admins only). */
export async function updateMember(userId: string, cities: string[], dailyCap: number) {
  const { error } = await createClient().rpc("update_member", {
    p_id: userId,
    p_cities: cities,
    p_daily_cap: dailyCap,
  });
  if (error) throw new Error(error.message);
}
