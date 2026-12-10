"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";

/** Niches the backend accepts (mirrors NicheEnum and the scrape_schedules CHECK). */
export const NICHES = [
  "restaurants",
  "salons",
  "gyms",
  "dental clinics",
  "real estate agents",
  "plumbers",
  "electricians",
  "auto repair",
  "pet stores",
  "photography studios",
  "tutoring centers",
  "yoga studios",
  "bakeries",
  "laundry services",
  "car wash",
] as const;
export type Niche = (typeof NICHES)[number];

export const TARGETS = [10, 20, 40, 60] as const;

export const capitalise = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);

/** SerpApi pages a run may use for a target (mirrors backend max_pages_for). */
export const maxSearchesFor = (target: number) => Math.max(1, Math.min(Math.ceil(target / 20) * 2, 8));

/** ISO weekdays, 1 = Monday. */
export const WEEKDAYS = [
  { n: 1, short: "Mon", long: "Monday" },
  { n: 2, short: "Tue", long: "Tuesday" },
  { n: 3, short: "Wed", long: "Wednesday" },
  { n: 4, short: "Thu", long: "Thursday" },
  { n: 5, short: "Fri", long: "Friday" },
  { n: 6, short: "Sat", long: "Saturday" },
  { n: 7, short: "Sun", long: "Sunday" },
] as const;

export interface Schedule {
  id: string;
  city: string;
  niche: Niche;
  target: number;
  days: number[];
  run_at: string; // "HH:MM:SS", India time
  enabled: boolean;
  next_run_at: string | null;
  last_run_at: string | null;
  last_run_id: string | null;
  last_status: "done" | "failed" | "skipped" | null;
  created_by: string | null;
  created_at: string;
}

export type ScheduleInput = Pick<Schedule, "city" | "niche" | "target" | "days" | "run_at">;

export const SCHEDULES_KEY = ["scrape-schedules"] as const;
export const MAX_SCHEDULES = 20;

export function useSchedules(enabled = true) {
  return useQuery<Schedule[]>({
    queryKey: SCHEDULES_KEY,
    enabled,
    queryFn: async () => {
      const { data, error } = await createClient()
        .from("scrape_schedules")
        .select("*")
        .order("created_at", { ascending: true });
      if (error) throw error;
      return data as Schedule[];
    },
  });
}

/** Plain message for a failed write. */
export function scheduleError(e: { code?: string; message?: string } | null): string {
  if (!e) return "Something went wrong.";
  if (e.code === "23505") return "That schedule already exists (same city, niche, days and time).";
  if (e.code === "22023") return e.message || "You can have at most 20 scheduled scrapes.";
  if (e.code === "42501") return "Only admins can change scheduled scrapes.";
  return e.message || "Something went wrong.";
}

export async function saveSchedule(input: ScheduleInput, id?: string) {
  const db = createClient();
  const { error } = id
    ? await db.from("scrape_schedules").update(input).eq("id", id)
    : await db.from("scrape_schedules").insert(input);
  if (error) throw new Error(scheduleError(error));
}

export async function setScheduleEnabled(id: string, enabled: boolean) {
  const { error } = await createClient().from("scrape_schedules").update({ enabled }).eq("id", id);
  if (error) throw new Error(scheduleError(error));
}

export async function deleteSchedule(id: string) {
  const { error } = await createClient().from("scrape_schedules").delete().eq("id", id);
  if (error) throw new Error(scheduleError(error));
}

/** "Mon, Wed, Fri" · "Every day" · "Weekdays" · "Weekends". */
export function describeDays(days: number[]): string {
  const set = [...new Set(days)].sort((a, b) => a - b);
  const key = set.join(",");
  if (key === "1,2,3,4,5,6,7") return "Every day";
  if (key === "1,2,3,4,5") return "Weekdays";
  if (key === "6,7") return "Weekends";
  return set.map((d) => WEEKDAYS[d - 1]?.short).filter(Boolean).join(", ");
}

/** "09:00:00" → "9:00 AM". */
export function formatTime(t: string): string {
  const [h, m] = t.split(":").map(Number);
  const suffix = h >= 12 ? "PM" : "AM";
  const hour = h % 12 === 0 ? 12 : h % 12;
  return `${hour}:${String(m).padStart(2, "0")} ${suffix}`;
}

/** An instant as India time: "Wed 9:00 AM", "Today 9:00 AM", "Tomorrow 9:00 AM". */
export function formatWhen(iso: string | null, now = new Date()): string {
  if (!iso) return "—";
  const d = new Date(iso);
  const day = (x: Date) => x.toLocaleDateString("en-CA", { timeZone: "Asia/Kolkata" });
  const time = d.toLocaleTimeString("en-US", {
    timeZone: "Asia/Kolkata",
    hour: "numeric",
    minute: "2-digit",
  });
  const today = day(now);
  const tomorrow = day(new Date(now.getTime() + 86_400_000));
  if (day(d) === today) return `Today ${time}`;
  if (day(d) === tomorrow) return `Tomorrow ${time}`;
  const weekday = d.toLocaleDateString("en-US", { timeZone: "Asia/Kolkata", weekday: "short" });
  const date = d.toLocaleDateString("en-IN", { timeZone: "Asia/Kolkata", day: "numeric", month: "short" });
  return `${weekday} ${date}, ${time}`;
}

/** Runs a schedule makes in an average month (52 weeks / 12). */
export function runsPerMonth(days: number[]): number {
  return Math.round((new Set(days).size * 52) / 12);
}

/** Most searches a schedule can use in a month. */
export function searchesPerMonth(days: number[], target: number): number {
  return runsPerMonth(days) * maxSearchesFor(target);
}

/** Searches kept back from scheduled runs (mirrors backend budget_reserve). */
export function budgetReserve(cap: number, share = 0.2): number {
  return Math.max(3, Math.ceil(cap * share));
}

// ---------------------------------------------------------------------------
// Scrape form helpers
// ---------------------------------------------------------------------------

export interface CitySuggestion {
  city: string;
  leads: number;
}

export function useCitySuggestions(enabled: boolean) {
  return useQuery<CitySuggestion[]>({
    queryKey: ["scrape-city-suggestions"],
    enabled,
    staleTime: 5 * 60_000,
    queryFn: async () => {
      const { data, error } = await createClient().rpc("scrape_city_suggestions");
      if (error) throw error;
      return (data ?? []) as CitySuggestion[];
    },
  });
}

export interface ScrapeProgress {
  searched: boolean;
  city_exhausted: boolean;
  areas: number;
  areas_done: number;
  used_up: boolean;
  pages_fetched: number;
  last_run_at: string | null;
}

export function useScrapeProgress(city: string, niche: string, enabled: boolean) {
  const c = city.trim();
  return useQuery<ScrapeProgress | null>({
    queryKey: ["scrape-progress", c.toLowerCase(), niche],
    enabled: enabled && c.length > 1 && !!niche,
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await createClient().rpc("scrape_progress", { p_city: c, p_niche: niche });
      if (error) throw error;
      return (data ?? null) as ScrapeProgress | null;
    },
  });
}

/** One line about how much of a city + niche is still unsearched. */
export function describeProgress(p: ScrapeProgress | null | undefined, city: string, niche: string): string | null {
  if (!p) return null;
  const where = `${niche} in ${city.trim()}`;
  if (!p.searched) return `${capitalise(where)} hasn't been searched yet.`;
  if (p.used_up)
    return `Every area of ${city.trim()} has been searched for ${niche}. Try another niche or a nearby city.`;
  if (p.areas > 0) {
    const left = Math.max(0, p.areas - p.areas_done);
    return `${capitalise(where)}: ${left} of ${p.areas} area${p.areas === 1 ? "" : "s"} left to search.`;
  }
  if (p.city_exhausted) return `${capitalise(where)}: the city-wide search is done; the next run moves on to its areas.`;
  return `${capitalise(where)}: ${p.pages_fetched} page${p.pages_fetched === 1 ? "" : "s"} searched so far; the next run continues from there.`;
}
