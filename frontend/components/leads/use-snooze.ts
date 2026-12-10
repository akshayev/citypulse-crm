"use client";

import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { followUpLabel } from "@/lib/leads/dates";
import { snoozeLead } from "@/lib/leads/mutations";

/** Reschedule a follow-up and refresh every lead view. Resolves true if it worked. */
export function useSnooze() {
  const queryClient = useQueryClient();
  return async function snooze(leadId: string, until: Date) {
    try {
      await snoozeLead(leadId, until);
      toast.success(`Follow-up set: ${followUpLabel(until.toISOString())}`);
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      queryClient.invalidateQueries({ queryKey: ["lead-activity", leadId] });
      return true;
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't set the follow-up.");
      return false;
    }
  };
}
