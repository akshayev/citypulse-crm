"use client";

import { useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { CalendarClock } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { followUpLabel, inDays, isOverdue } from "@/lib/leads/dates";
import { updateLead } from "@/lib/leads/mutations";
import type { Lead } from "@/lib/leads/types";
import { cn } from "@/lib/utils";

/** Show and reschedule the next follow-up without logging a contact. */
export function FollowUpPicker({ lead }: { lead: Lead }) {
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const at = lead.next_follow_up_at;

  async function set(date: Date) {
    setOpen(false);
    try {
      await updateLead(lead, { next_follow_up_at: date.toISOString() });
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      toast.success(`Follow-up set: ${followUpLabel(date.toISOString())}`);
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't set the follow-up.");
    }
  }

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <Button
          variant="outline"
          size="sm"
          data-testid="follow-up-chip"
          className={cn(isOverdue(at) && "border-destructive/40 text-destructive hover:text-destructive")}
        >
          <CalendarClock className="size-3.5" />
          {at ? `Follow up ${followUpLabel(at)}` : "Set follow-up"}
        </Button>
      </PopoverTrigger>
      <PopoverContent className="w-60 space-y-2" align="start">
        <div className="grid grid-cols-3 gap-1">
          {[
            [1, "Tomorrow"],
            [3, "3 days"],
            [7, "1 week"],
          ].map(([days, label]) => (
            <Button key={label} variant="secondary" size="sm" className="text-xs" onClick={() => set(inDays(days as number))}>
              {label}
            </Button>
          ))}
        </div>
        <Input
          type="date"
          aria-label="Follow-up date"
          min={inDays(1).toLocaleDateString("en-CA")}
          onChange={(e) => e.target.value && set(new Date(`${e.target.value}T10:00:00`))}
        />
      </PopoverContent>
    </Popover>
  );
}
