"use client";

import { useEffect, useState } from "react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { Bell } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { useTodayQueue } from "@/lib/leads/data";
import { followUpLabel, isOverdue } from "@/lib/leads/dates";
import { syncPush } from "@/lib/push";
import { cn } from "@/lib/utils";

/** Follow-ups due today (and overdue), with the count in the tab title too. */
export function RemindersBell() {
  const pathname = usePathname();
  const [open, setOpen] = useState(false);
  const { data } = useTodayQueue("mine");
  const due = (data ?? []).filter((i) => i.bucket === "overdue" || i.bucket === "today").map((i) => i.lead);
  const count = due.length;

  // Keep this device's push subscription current.
  useEffect(() => {
    syncPush().catch(() => {});
  }, []);

  useEffect(() => {
    // After Next has set the page's own title.
    const timer = setTimeout(() => {
      const base = document.title.replace(/^\(\d+\) /, "");
      document.title = count ? `(${count}) ${base}` : base;
    }, 100);
    return () => clearTimeout(timer);
  }, [count, pathname]);

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <Button
          variant="ghost"
          size="icon"
          className="relative"
          aria-label={count ? `${count} follow-ups due` : "No follow-ups due"}
          data-testid="bell"
        >
          <Bell className="size-4" />
          {count > 0 && (
            <span className="absolute -top-0.5 -right-0.5 flex h-4 min-w-4 items-center justify-center rounded-full bg-primary px-1 text-[10px] font-semibold text-primary-foreground tabular-nums">
              {count > 99 ? "99+" : count}
            </span>
          )}
        </Button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-72 p-2">
        <p className="px-2 py-1 text-sm font-semibold">Follow-ups</p>
        {count === 0 ? (
          <p className="px-2 py-3 text-xs text-muted-foreground">Nothing due today.</p>
        ) : (
          <ul>
            {due.slice(0, 8).map((lead) => (
              <li key={lead.id}>
                <Link
                  href={`/dashboard/leads/${lead.id}`}
                  onClick={() => setOpen(false)}
                  className="flex items-center justify-between gap-2 rounded-md px-2 py-1.5 text-sm hover:bg-accent"
                >
                  <span className="truncate">{lead.cleaned_shops?.shop_name}</span>
                  <span
                    className={cn(
                      "shrink-0 text-xs",
                      isOverdue(lead.next_follow_up_at) ? "font-medium text-destructive" : "text-muted-foreground"
                    )}
                  >
                    {lead.next_follow_up_at && followUpLabel(lead.next_follow_up_at)}
                  </span>
                </Link>
              </li>
            ))}
          </ul>
        )}
        <Button asChild variant="secondary" size="sm" className="mt-1 w-full">
          <Link href="/dashboard" onClick={() => setOpen(false)}>
            Open Today
          </Link>
        </Button>
      </PopoverContent>
    </Popover>
  );
}
