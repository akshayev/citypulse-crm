"use client";

import { useState } from "react";
import { CalendarClock } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { followUpLabel, isOverdue, isPast } from "@/lib/leads/dates";
import type { Lead } from "@/lib/leads/types";
import { cn } from "@/lib/utils";
import { FollowUpFields } from "./follow-up-fields";
import { useSnooze } from "./use-snooze";

/** Show and reschedule the next follow-up without logging a contact. */
export function FollowUpPicker({ lead }: { lead: Lead }) {
  const snooze = useSnooze();
  const [open, setOpen] = useState(false);
  const [date, setDate] = useState<Date | null>(null);
  const at = lead.next_follow_up_at;

  return (
    <Popover
      open={open}
      onOpenChange={(o) => {
        setOpen(o);
        if (o) setDate(null);
      }}
    >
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
      <PopoverContent className="w-80 max-w-[calc(100vw-2rem)] space-y-3" align="start">
        <FollowUpFields value={date} onChange={setDate} />
        <Button
          size="sm"
          className="w-full"
          disabled={!date || isPast(date)}
          onClick={async () => {
            setOpen(false);
            await snooze(lead.id, date!, !lead.assigned_to);
          }}
        >
          Set follow-up
        </Button>
      </PopoverContent>
    </Popover>
  );
}
