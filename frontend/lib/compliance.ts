"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";

/** Phase 9: Do-Not-Contact, contact cap, record source, audit log. */

export interface LeadCompliance {
  dnc: boolean;
  dnc_reason: string | null;
  recent_attempts: number;
  contact_cap: number;
  contact_window_days: number;
  source: string | null;
  first_seen_at: string | null;
  first_seen_by: string | null;
  run: { id: string; city: string | null; niche: string | null; trigger: string | null } | null;
  anonymised_at: string | null;
}

export function useLeadCompliance(leadId: string) {
  return useQuery<LeadCompliance | null>({
    // Under "leads" so realtime and every lead mutation refresh it too.
    queryKey: ["leads", "compliance", leadId],
    queryFn: async () => {
      const { data, error } = await createClient().rpc("lead_compliance", { p_lead: leadId });
      if (error) throw error;
      return (data ?? null) as LeadCompliance | null;
    },
  });
}

export const SOURCE_LABEL: Record<string, string> = {
  google_maps: "Google Maps",
  google_maps_browser: "Google Maps (browser fallback)",
  duplicate_review: "Google Maps, kept in duplicate review",
  manual: "Added by hand",
};

/** At or over the cap: the next contact needs a confirmation. */
export function overContactCap(attempts: number | undefined, cap: number | undefined): boolean {
  if (!cap || cap < 1) return false;
  return (attempts ?? 0) >= cap;
}

/** "1 try this week" / "3 tries in 10 days". */
export function attemptsLabel(attempts: number, windowDays: number): string {
  const tries = `${attempts} ${attempts === 1 ? "try" : "tries"}`;
  return windowDays === 7 ? `${tries} this week` : `${tries} in ${windowDays} days`;
}

// ---------------------------------------------------------------------------
// Do-Not-Contact list
// ---------------------------------------------------------------------------
export interface DncRow {
  id: string;
  phone: string | null;
  website_domain: string | null;
  place_id: string | null;
  shop_name: string | null;
  reason: string | null;
  blocked_at: string;
  blocked_by_name: string | null;
  total: number;
}

export const DNC_PAGE = 50;

export function useDncList(search: string, page: number) {
  return useQuery<{ rows: DncRow[]; total: number }>({
    queryKey: ["dnc", search, page],
    placeholderData: (prev) => prev,
    queryFn: async () => {
      const { data, error } = await createClient().rpc("dnc_list", {
        p_search: search || null,
        p_limit: DNC_PAGE,
        p_offset: page * DNC_PAGE,
      });
      if (error) throw error;
      const rows = (data ?? []) as DncRow[];
      return { rows, total: Number(rows[0]?.total ?? 0) };
    },
  });
}

export async function addToDnc(input: { phone?: string; website?: string; shopName?: string; reason?: string }) {
  const { data, error } = await createClient().rpc("dnc_add", {
    p_phone: input.phone || null,
    p_website: input.website || null,
    p_shop_name: input.shopName || null,
    p_reason: input.reason || null,
  });
  if (error) throw new Error(error.message);
  return Number(data ?? 0);
}

export async function removeFromDnc(id: string, reason: string) {
  const { error } = await createClient().rpc("dnc_remove", { p_id: id, p_reason: reason });
  if (error) throw new Error(error.message);
}

export async function forgetBusiness(leadId: string, reason: string) {
  const { error } = await createClient().rpc("forget_business", { p_lead: leadId, p_reason: reason });
  if (error) throw new Error(error.message);
}

export async function setContactCap(cap: number, days: number) {
  const { error } = await createClient().rpc("set_contact_cap", { p_cap: cap, p_days: days });
  if (error) throw new Error(error.message);
}

// ---------------------------------------------------------------------------
// Audit log
// ---------------------------------------------------------------------------
export interface AuditEntry {
  id: number;
  at: string;
  actor: string | null;
  action: string;
  entity: string | null;
  entity_id: string | null;
  details: Record<string, unknown>;
}

export const AUDIT_PAGE = 50;

export const AUDIT_ACTIONS: { id: string; label: string }[] = [
  { id: "export", label: "Exports" },
  { id: "dnc_add", label: "Added to Do-Not-Contact" },
  { id: "dnc_remove", label: "Removed from Do-Not-Contact" },
  { id: "forget_business", label: "Erased businesses" },
  { id: "lead_delete", label: "Deleted leads" },
  { id: "bulk_assign", label: "Bulk assignment" },
  { id: "role_change", label: "Role changes" },
  { id: "member_deactivate", label: "Deactivations" },
  { id: "member_activate", label: "Reactivations" },
  { id: "account_created", label: "New accounts" },
  { id: "settings_change", label: "Settings" },
  { id: "retention_run", label: "Data retention" },
];

export function useAuditLog(filters: { action: string; actor: string }, page: number) {
  return useQuery<{ rows: AuditEntry[]; total: number }>({
    queryKey: ["audit", filters, page],
    placeholderData: (prev) => prev,
    queryFn: async () => {
      let q = createClient()
        .from("audit_log")
        .select("*", { count: "exact" })
        .order("at", { ascending: false })
        .order("id", { ascending: false })
        .range(page * AUDIT_PAGE, page * AUDIT_PAGE + AUDIT_PAGE - 1);
      if (filters.action) q = q.eq("action", filters.action);
      if (filters.actor === "system") q = q.is("actor", null);
      else if (filters.actor) q = q.eq("actor", filters.actor);
      const { data, error, count } = await q;
      if (error) throw error;
      return { rows: (data ?? []) as AuditEntry[], total: count ?? 0 };
    },
  });
}

const n = (v: unknown) => Number(v ?? 0).toLocaleString("en-IN");
const str = (v: unknown) => (typeof v === "string" && v.trim() ? v.trim() : null);

/** Filters of an export, in words: "Kochi · salons · “spa”". */
export function describeFilters(f: unknown): string | null {
  if (!f || typeof f !== "object") return null;
  const o = f as Record<string, unknown>;
  const parts: string[] = [];
  if (str(o.city)) parts.push(String(o.city));
  if (str(o.niche)) parts.push(String(o.niche));
  if (Array.isArray(o.statuses) && o.statuses.length) parts.push(o.statuses.join(", "));
  if (Array.isArray(o.tags) && o.tags.length) parts.push(`tags: ${o.tags.join(", ")}`);
  if (str(o.q)) parts.push(`“${o.q}”`);
  if (str(o.due)) parts.push(`due: ${o.due}`);
  if (str(o.owner) && o.owner !== "any") parts.push(`owner: ${o.owner}`);
  if (Number(o.heat_min) > 0) parts.push(`heat ≥ ${o.heat_min}`);
  return parts.length ? parts.join(" · ") : null;
}

/** Which part of a business a Do-Not-Contact row covers: " (phone 98765 43210)". */
function dncItem(d: Record<string, unknown>): string {
  if (!str(d.shop_name)) return ""; // the name already is the phone / website
  if (str(d.phone)) return ` (phone ${d.phone})`;
  if (str(d.website)) return ` (website ${d.website})`;
  if (str(d.place_id)) return " (Google listing)";
  return "";
}

/** One plain sentence for an audit entry (the actor's name is shown separately). */
export function describeAudit(e: AuditEntry, names: Map<string, string>): string {
  const d = e.details ?? {};
  const who = (id: unknown) => (typeof id === "string" && names.get(id)) || "a teammate";
  const what = str(d.shop_name) ?? str(d.phone) ?? str(d.website) ?? "a business";
  switch (e.action) {
    case "export": {
      const f = describeFilters(d.filters);
      return `exported ${n(d.rows)} lead${Number(d.rows) === 1 ? "" : "s"}${f ? ` (${f})` : " (all leads)"}`;
    }
    case "dnc_add":
      return `added ${what}${dncItem(d)} to Do-Not-Contact${str(d.reason) ? ` — ${d.reason}` : ""}`;
    case "dnc_remove":
      return `removed ${what}${dncItem(d)} from Do-Not-Contact${str(d.reason) ? ` — ${d.reason}` : ""}`;
    case "forget_business":
      return `erased ${what}${str(d.city) ? ` (${d.city})` : ""}${str(d.reason) ? ` — ${d.reason}` : ""}`;
    case "lead_delete":
      return `deleted the lead ${what}`;
    case "bulk_assign":
      return d.to ? `gave ${n(d.count)} leads to ${who(d.to)}` : `unassigned ${n(d.count)} leads`;
    case "role_change":
      return `made ${str(d.name) ?? "a teammate"} ${d.to === "admin" ? "an admin" : "a sales rep"}`;
    case "member_deactivate":
      return `deactivated ${str(d.name) ?? "a teammate"}`;
    case "member_activate":
      return `reactivated ${str(d.name) ?? "a teammate"}`;
    case "account_created":
      return `created an account for ${str(d.email) ?? "a teammate"}`;
    case "settings_change":
      if ("leaderboard_visible" in d) return d.leaderboard_visible ? "shared the leaderboard with reps" : "hid the leaderboard from reps";
      if ("contact_cap" in d) return `set the contact warning to ${d.contact_cap} tries in ${d.contact_window_days} days`;
      return "changed a setting";
    case "retention_run":
      return `cleaned up old data: ${n(d.raw_scrapes)} raw scrape results, ${n(d.pipeline_runs)} old runs, ${n(d.leads_blanked)} leads lost over a year ago blanked`;
    default:
      return e.action.replace(/_/g, " ");
  }
}
