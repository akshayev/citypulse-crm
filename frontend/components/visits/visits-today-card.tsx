"use client";

import Link from "next/link";
import { ChevronRight, MapPinned } from "lucide-react";
import { Card } from "@/components/ui/card";
import { useVisitPlan } from "@/lib/visits/data";

/** Today: progress on the day's planned visits. Hidden when nothing is planned. */
export function VisitsTodayCard() {
  const { data: plan } = useVisitPlan();
  const total = plan?.stops.length ?? 0;
  if (!total) return null;
  const done = plan!.stops.filter((s) => s.visited_at).length;
  const next = plan!.stops.find((s) => !s.visited_at)?.lead.cleaned_shops?.shop_name;
  return (
    <Card className="p-0" data-testid="visits-today">
      <Link
        href="/dashboard/map?plan=1"
        className="flex items-center gap-3 p-3 text-foreground no-underline hover:bg-accent/50"
      >
        <MapPinned className="size-5 shrink-0 text-primary" />
        <span className="min-w-0 flex-1 text-sm">
          <span className="font-medium">
            Visits today: {done} of {total} done
          </span>
          {next && <span className="block truncate text-muted-foreground">Next: {next}</span>}
        </span>
        <ChevronRight className="size-4 text-muted-foreground" />
      </Link>
    </Card>
  );
}
