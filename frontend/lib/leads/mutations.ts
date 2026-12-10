import { toast } from "sonner";
import { createClient } from "@/lib/supabase/client";
import type { LeadStatus } from "./stages";
import type { LostReason } from "./outcomes";

export interface StageExtras {
  lost_reason?: LostReason;
  lost_note?: string | null;
  deal_value?: number | null;
}

/**
 * Direct field update with claim-on-action: an unassigned lead becomes the
 * caller's (RLS requires it). The row is selected back so an update blocked by
 * RLS is reported instead of silently "succeeding".
 */
export async function updateLead(
  lead: { id: string; assigned_to: string | null },
  updates: Record<string, unknown>
) {
  const supabase = createClient();
  const patch = { ...updates };
  if (!lead.assigned_to) {
    const {
      data: { user },
    } = await supabase.auth.getUser();
    if (user) patch.assigned_to = user.id;
  }
  const { data, error } = await supabase.from("crm_leads").update(patch).eq("id", lead.id).select("id");
  if (error) throw error;
  if (!data?.length) throw new Error("You don't have permission to change this lead.");
  if (!lead.assigned_to) announceClaim();
}

/** Working an unassigned lead makes it yours; say so once it happens. */
export function announceClaim() {
  toast.info("Claimed — this lead is now yours.", { id: "claimed" });
}

async function rpc<T>(name: string, params: Record<string, unknown>) {
  const { data, error } = await createClient().rpc(name, params);
  if (error) throw new Error(error.message);
  return data as T;
}

/** Take an unassigned lead. Fails if a teammate got there first. */
export const claimLead = (leadId: string) => rpc<void>("claim_lead", { p_lead: leadId });

/** Put one of your leads back in the pool (admins: anyone's). */
export const releaseLead = (leadId: string) => rpc<void>("release_lead", { p_lead: leadId });

/** Admins: give leads to a teammate (null = back to the pool). Returns how many changed. */
export const assignLeads = (leadIds: string[], to: string | null) =>
  rpc<number>("assign_leads", { p_leads: leadIds, p_to: to });

/** Admins: hand out unassigned New leads by city. Returns how many were assigned. */
export const autoAssignPool = (limit = 500) => rpc<number>("auto_assign_pool", { p_limit: limit });

export function setLeadStage(
  lead: { id: string; assigned_to: string | null },
  status: LeadStatus,
  extras: StageExtras = {}
) {
  return updateLead(lead, { status, ...extras });
}

/** Move the next follow-up (no contact made). Recorded in the lead's history. */
export async function snoozeLead(leadId: string, until: Date) {
  const { error } = await createClient().rpc("snooze_lead", { p_lead: leadId, p_until: until.toISOString() });
  if (error) throw new Error(error.message);
}
