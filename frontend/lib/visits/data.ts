"use client";

import { useQuery, useQueryClient } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import type { Lead, LeadFilters } from "@/lib/leads/types";
import type { LeadStatus } from "@/lib/leads/stages";
import { parseLatLng, type LatLng } from "./geo";

/**
 * Map pins and the day's visit plan. Keys start with "leads", so realtime lead
 * changes (a teammate claiming a planned lead, say) refresh them too.
 */

export interface MapLead {
  id: string;
  shop_name: string;
  lat: number;
  lng: number;
  status: LeadStatus;
  heat_score: number | null;
  assigned_to: string | null;
  owner: "you" | "teammate" | "unassigned";
  owner_name: string | null;
  next_follow_up_at: string | null;
  phone: string | null;
  address: string | null;
  city: string | null;
  niche: string | null;
  in_plan_today: boolean;
  dnc: boolean;
  recent_attempts: number;
}

export interface PlanStop {
  position: number;
  visited_at: string | null;
  lead: Lead;
  point: LatLng | null;
}

export interface VisitPlan {
  date: string;
  stops: PlanStop[];
  hidden: number;
}

async function rpc<T>(name: string, params: Record<string, unknown> = {}) {
  const { data, error } = await createClient().rpc(name, params);
  if (error) throw new Error(error.message);
  return data as T;
}

export function useMapLeads(filters: LeadFilters, includeClosed: boolean) {
  const { heatMin, ...rest } = filters;
  return useQuery({
    queryKey: ["leads", "map", filters, includeClosed],
    queryFn: () =>
      rpc<MapLead[]>("map_leads", { p_filters: { ...rest, heat_min: heatMin }, p_include_closed: includeClosed }),
    placeholderData: (prev) => prev,
  });
}

export const PLAN_KEY = ["leads", "visits", "today"] as const;

export function useVisitPlan() {
  return useQuery({
    queryKey: PLAN_KEY,
    queryFn: async () => {
      const raw = await rpc<{ date: string; hidden: number; stops: Omit<PlanStop, "point">[] }>("visit_plan");
      return {
        ...raw,
        stops: raw.stops.map((s) => ({ ...s, point: parseLatLng(s.lead.cleaned_shops?.lat_lng) })),
      } satisfies VisitPlan;
    },
  });
}

export const planAdd = (leadIds: string[]) => rpc<number>("plan_add", { p_leads: leadIds });
export const planRemove = (leadId: string) => rpc<void>("plan_remove", { p_lead: leadId });
export const planReorder = (leadIds: string[]) => rpc<void>("plan_reorder", { p_leads: leadIds });

/** Refresh pins, the plan and lead views after a plan change or check-in. */
export function useRefreshVisits() {
  const queryClient = useQueryClient();
  return () =>
    Promise.all([
      queryClient.invalidateQueries({ queryKey: ["leads"] }),
      queryClient.invalidateQueries({ queryKey: ["lead-activity"] }),
    ]);
}
