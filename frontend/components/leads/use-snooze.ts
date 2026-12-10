"use client";

import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { followUpLabel } from "@/lib/leads/dates";
import { announceClaim, snoozeLead } from "@/lib/leads/mutations";

/** Reschedule a follow-up and refresh every lead view. Resolves true if it worked. */
export function useSnooze() {
  const queryClient = useQueryClient();
  /** wasUnassigned: the lead was in the pool, so this makes it the caller's. */
  return async function snooze(leadId: string, until: Date, wasUnassigned = false) {
    try {
      await snoozeLead(leadId, until);
      toast.success(`Follow-up set: ${followUpLabel(until.toISOString())}`);
      if (wasUnassigned) announceClaim();
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      queryClient.invalidateQueries({ queryKey: ["lead-activity", leadId] });
      return true;
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't set the follow-up.");
      return false;
    }
  };
}
