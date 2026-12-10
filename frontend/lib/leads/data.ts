"use client";

import { useInfiniteQuery, useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import type { Lead, LeadFilters, SortMode } from "./types";
import type { LeadStatus } from "./stages";

/**
 * Lead reads. Every key starts with "leads" so realtime and mutations can
 * refresh all of them with one invalidation.
 */

/** The database functions take snake_case keys. */
function toRpc<T extends Partial<LeadFilters>>({ heatMin, ...rest }: T) {
  return { ...rest, heat_min: heatMin };
}

export async function searchLeads(filters: Partial<LeadFilters> & { sort?: SortMode; limit?: number; offset?: number }) {
  const { data, error } = await createClient().rpc("search_leads", { p: toRpc(filters) });
  if (error) throw error;
  const rows = (data ?? []) as { lead: Lead; total_count: number }[];
  return { leads: rows.map((r) => r.lead), total: Number(rows[0]?.total_count ?? 0) };
}

export function useLeadSearch(filters: LeadFilters, sort: SortMode, pageSize = 50) {
  const query = useInfiniteQuery({
    queryKey: ["leads", "search", filters, sort, pageSize],
    initialPageParam: 0,
    queryFn: ({ pageParam }) => searchLeads({ ...filters, sort, limit: pageSize, offset: pageParam }),
    getNextPageParam: (last, pages) => {
      const loaded = pages.reduce((n, p) => n + p.leads.length, 0);
      return last.leads.length > 0 && loaded < last.total ? loaded : undefined;
    },
    placeholderData: (prev) => prev, // no flashing while filters change
  });

  // A row can move between pages while someone else edits; never render it twice.
  const seen = new Set<string>();
  const leads = (query.data?.pages ?? [])
    .flatMap((p) => p.leads)
    .filter((l) => !seen.has(l.id) && seen.add(l.id));

  return { ...query, leads, total: query.data?.pages[0]?.total ?? 0 };
}

export interface StageCount {
  status: LeadStatus;
  n: number;
  avg_heat: number;
}

/** Leads per stage for the current filters (the stage filter itself is ignored). */
export function useLeadCounts(filters: Partial<LeadFilters> = {}) {
  const { statuses: _ignored, ...rest } = filters;
  void _ignored;
  const query = useQuery({
    queryKey: ["leads", "counts", rest],
    queryFn: async () => {
      const { data, error } = await createClient().rpc("lead_counts", { p: toRpc(rest) });
      if (error) throw error;
      return ((data ?? []) as StageCount[]).map((r) => ({
        status: r.status,
        n: Number(r.n),
        avg_heat: Number(r.avg_heat ?? 0),
      }));
    },
    placeholderData: (prev) => prev,
  });
  const byStatus = Object.fromEntries((query.data ?? []).map((r) => [r.status, r.n])) as Partial<
    Record<LeadStatus, number>
  >;
  const total = (query.data ?? []).reduce((n, r) => n + r.n, 0);
  return { ...query, byStatus, total };
}

export function useLead(id: string) {
  return useQuery({
    queryKey: ["leads", "one", id],
    queryFn: async () => {
      const { data, error } = await createClient()
        .from("crm_leads")
        .select("*, cleaned_shops(*)")
        .eq("id", id)
        .maybeSingle();
      if (error) throw error;
      return data as Lead | null;
    },
  });
}

export type TodayBucket = "overdue" | "today" | "new_hot" | "no_next_step";
export type TodayScope = "mine" | "team";
export interface TodayItem {
  bucket: TodayBucket;
  lead: Lead;
}

export const TODAY_BUCKETS: { id: TodayBucket; title: string; short: string }[] = [
  { id: "overdue", title: "Overdue", short: "overdue" },
  { id: "today", title: "Due today", short: "today" },
  { id: "new_hot", title: "New hot leads", short: "new hot leads" },
  { id: "no_next_step", title: "Needs a next step", short: "need a next step" },
];

/** The signed-in user's work for today ("team" is honoured for admins only). */
export function useTodayQueue(scope: TodayScope) {
  return useQuery({
    queryKey: ["leads", "today", scope],
    queryFn: async () => {
      const { data, error } = await createClient().rpc("today_queue", { p: { scope } });
      if (error) throw error;
      return (data ?? []) as TodayItem[];
    },
    // Follow-ups come due and the day rolls over without any row changing.
    refetchInterval: 5 * 60 * 1000,
  });
}
