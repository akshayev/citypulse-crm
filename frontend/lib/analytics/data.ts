"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import type { LeadStatus } from "@/lib/leads/stages";
import type { DateRange } from "./range";

/**
 * Sales analytics (sales_stats / team_leaderboard in the database). Keys start
 * with "leads", so realtime lead changes refresh the numbers.
 */

export interface Kpis {
  won: number;
  lost: number;
  revenue: number;
  avg_deal: number | null;
  win_rate: number | null;
  avg_days_to_close: number | null;
  new_leads: number;
  attempts: number;
  positive: number;
}

export interface TrendPoint {
  start: string;
  won: number;
  revenue: number;
  calls: number;
  whatsapp: number;
  visits: number;
}

export interface StageCount {
  stage: LeadStatus;
  n: number;
}

export interface Band {
  band: "hot" | "warm" | "cold";
  won: number;
  lost: number;
  win_rate: number | null;
}

export interface BreakdownRow {
  name: string;
  other: boolean;
  leads: number;
  won: number;
  lost: number;
  revenue: number;
  win_rate: number | null;
}

export interface Effort {
  calls: number;
  calls_positive: number;
  whatsapp: number;
  whatsapp_positive: number;
  visits: number;
  visits_positive: number;
  checkins: number;
  checkins_verified: number;
}

export interface SalesStats {
  from: string;
  to: string;
  owner: string | null;
  unit: "day" | "week";
  kpis: { current: Kpis; previous: Kpis };
  trend: TrendPoint[];
  funnel: StageCount[];
  pipeline: StageCount[];
  bands: Band[];
  cities: BreakdownRow[];
  niches: BreakdownRow[];
  lost_reasons: { reason: string; n: number }[];
  effort: Effort;
}

export interface LeaderRow {
  id: string;
  name: string;
  role: string;
  won: number;
  revenue: number;
  win_rate: number | null;
  calls: number;
  whatsapp: number;
  visits: number;
  checkins_verified: number;
  positive: number;
  open_leads: number;
  overdue: number;
}

const num = (v: unknown) => (v == null ? 0 : Number(v));
const numOrNull = (v: unknown) => (v == null ? null : Number(v));

function toKpis(k: Record<string, unknown>): Kpis {
  return {
    won: num(k.won),
    lost: num(k.lost),
    revenue: num(k.revenue),
    avg_deal: numOrNull(k.avg_deal),
    win_rate: numOrNull(k.win_rate),
    avg_days_to_close: numOrNull(k.avg_days_to_close),
    new_leads: num(k.new_leads),
    attempts: num(k.attempts),
    positive: num(k.positive),
  };
}

/** owner: null = everyone (admins); reps always get their own numbers. */
export function useSalesStats(range: DateRange, owner: string | null, enabled = true) {
  return useQuery<SalesStats>({
    queryKey: ["leads", "analytics", range.from, range.to, owner],
    enabled,
    placeholderData: (prev) => prev,
    queryFn: async () => {
      const { data, error } = await createClient().rpc("sales_stats", {
        p_from: range.from,
        p_to: range.to,
        p_owner: owner,
      });
      if (error) throw new Error(error.message);
      const d = data as SalesStats & { kpis: { current: Record<string, unknown>; previous: Record<string, unknown> } };
      return {
        ...d,
        kpis: { current: toKpis(d.kpis.current), previous: toKpis(d.kpis.previous) },
        trend: d.trend.map((t) => ({ ...t, revenue: num(t.revenue) })),
        bands: d.bands.map((b) => ({ ...b, win_rate: numOrNull(b.win_rate) })),
        cities: d.cities.map((r) => ({ ...r, revenue: num(r.revenue), win_rate: numOrNull(r.win_rate) })),
        niches: d.niches.map((r) => ({ ...r, revenue: num(r.revenue), win_rate: numOrNull(r.win_rate) })),
      };
    },
  });
}

export function useLeaderboard(range: DateRange, enabled: boolean) {
  return useQuery<LeaderRow[]>({
    queryKey: ["leads", "leaderboard", range.from, range.to],
    enabled,
    placeholderData: (prev) => prev,
    queryFn: async () => {
      const { data, error } = await createClient().rpc("team_leaderboard", {
        p_from: range.from,
        p_to: range.to,
      });
      if (error) throw new Error(error.message);
      return ((data ?? []) as Record<string, unknown>[]).map((r) => ({
        id: String(r.id),
        name: String(r.name),
        role: String(r.role),
        won: num(r.won),
        revenue: num(r.revenue),
        win_rate: numOrNull(r.win_rate),
        calls: num(r.calls),
        whatsapp: num(r.whatsapp),
        visits: num(r.visits),
        checkins_verified: num(r.checkins_verified),
        positive: num(r.positive),
        open_leads: num(r.open_leads),
        overdue: num(r.overdue),
      }));
    },
  });
}

export const TEAM_SETTINGS_KEY = ["team-settings"];

export interface TeamSettings {
  leaderboard_visible: boolean;
  /** Calls + WhatsApp to one lead within contact_window_days before a warning. */
  contact_cap: number;
  contact_window_days: number;
  retention_last_run: string | null;
  retention_last_counts: Record<string, number | boolean> | null;
}

export function useTeamSettings() {
  return useQuery<TeamSettings>({
    queryKey: TEAM_SETTINGS_KEY,
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await createClient()
        .from("team_settings")
        .select("leaderboard_visible, contact_cap, contact_window_days, retention_last_run, retention_last_counts")
        .maybeSingle();
      if (error) throw new Error(error.message);
      return {
        leaderboard_visible: !!data?.leaderboard_visible,
        contact_cap: data?.contact_cap ?? 3,
        contact_window_days: data?.contact_window_days ?? 7,
        retention_last_run: data?.retention_last_run ?? null,
        retention_last_counts: data?.retention_last_counts ?? null,
      };
    },
  });
}

export async function setLeaderboardVisible(visible: boolean) {
  const { error } = await createClient().rpc("set_leaderboard_visible", { p_visible: visible });
  if (error) throw new Error(error.message);
}

// ---- formatting --------------------------------------------------------

const inr = new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 0 });
const inrCompact = new Intl.NumberFormat("en-IN", {
  style: "currency",
  currency: "INR",
  notation: "compact",
  maximumFractionDigits: 1,
});
const count = new Intl.NumberFormat("en-IN");

/** ₹1,23,456 (compact ₹1.2L once it's big, when asked). */
export function formatInr(n: number, compact = false): string {
  return compact && Math.abs(n) >= 100_000 ? inrCompact.format(n) : inr.format(n);
}

export function formatCount(n: number): string {
  return count.format(n);
}

export function formatPct(rate: number | null | undefined): string {
  return rate == null ? "—" : `${Math.round(rate * 100)}%`;
}
