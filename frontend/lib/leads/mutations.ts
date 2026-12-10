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
}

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
