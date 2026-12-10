"use client";

import { useState } from "react";
import { AlarmClock } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from "@/components/ui/dropdown-menu";
import { inDays, inHours, isPast } from "@/lib/leads/dates";
import type { Lead } from "@/lib/leads/types";
import { FollowUpFields } from "./follow-up-fields";
import { useSnooze } from "./use-snooze";

/** "Not now": push a lead's follow-up to later. */
export function SnoozeMenu({
  lead,
  onSnoozed,
  open,
  onOpenChange,
  label = false,
}: {
  lead: Lead;
  onSnoozed?: () => void;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  /** Show the word "Snooze" beside the icon. */
  label?: boolean;
}) {
  const snooze = useSnooze();
  const [picking, setPicking] = useState(false);
  const [date, setDate] = useState<Date | null>(null);
  const name = lead.cleaned_shops?.shop_name || "lead";

  async function run(until: Date) {
    if (await snooze(lead.id, until, !lead.assigned_to)) onSnoozed?.();
  }

  return (
    <>
      <DropdownMenu open={open} onOpenChange={onOpenChange}>
        <DropdownMenuTrigger asChild>
          <Button
            variant="outline"
            size={label ? "sm" : "icon"}
            className={label ? undefined : "size-9"}
            aria-label={`Snooze ${name}`}
          >
            <AlarmClock className="size-4" />
            {label && "Snooze"}
          </Button>
        </DropdownMenuTrigger>
        <DropdownMenuContent align="end">
          <DropdownMenuItem onSelect={() => run(inHours(2))}>In 2 hours</DropdownMenuItem>
          <DropdownMenuItem onSelect={() => run(inDays(1))}>Tomorrow</DropdownMenuItem>
          <DropdownMenuItem onSelect={() => run(inDays(7))}>Next week</DropdownMenuItem>
          <DropdownMenuItem
            onSelect={() => {
              setDate(null);
              setPicking(true);
            }}
          >
            Pick a time…
          </DropdownMenuItem>
        </DropdownMenuContent>
      </DropdownMenu>

      {picking && (
        <Dialog open onOpenChange={setPicking}>
          <DialogContent className="max-w-sm">
            <DialogHeader>
              <DialogTitle>Snooze until</DialogTitle>
              <DialogDescription>{name}</DialogDescription>
            </DialogHeader>
            <FollowUpFields value={date} onChange={setDate} />
            <div className="flex justify-end gap-2">
              <Button variant="ghost" onClick={() => setPicking(false)}>
                Cancel
              </Button>
              <Button
                disabled={!date || isPast(date)}
                onClick={() => {
                  setPicking(false);
                  void run(date!);
                }}
              >
                Snooze
              </Button>
            </div>
          </DialogContent>
        </Dialog>
      )}
    </>
  );
}
