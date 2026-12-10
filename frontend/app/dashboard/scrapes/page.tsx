"use client";

export const dynamic = "force-dynamic";

import { useEffect } from "react";
import { useRouter } from "next/navigation";
import { useQuery } from "@tanstack/react-query";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { ScrapeHistory } from "@/components/jobs/scrape-history";
import { DuplicatesReview } from "@/components/leads/duplicates-review";
import { SystemHealth } from "@/components/jobs/system-health";
import { ScheduledScrapes } from "@/components/jobs/schedules";
import { useRole } from "@/lib/hooks/use-role";
import { useCurrentUser } from "@/lib/hooks/use-current-user";

interface Usage {
  serpapi_month_used?: number;
  serpapi_month_limit?: number;
}

/** Admin: SerpApi budget, scrape history and duplicate review. */
export default function ScrapesPage() {
  const router = useRouter();
  const { isAdmin, loading } = useRole();
  const { user: me } = useCurrentUser();

  // Reps have no business here (data is protected server-side too).
  useEffect(() => {
    if (!loading && !isAdmin) router.replace("/dashboard");
  }, [loading, isAdmin, router]);

  const { data: usage } = useQuery<Usage | null>({
    queryKey: ["api-usage"],
    enabled: isAdmin,
    queryFn: async () => {
      const res = await fetch("/api/usage");
      return res.ok ? res.json() : null;
    },
  });

  if (loading || !isAdmin) {
    return <Skeleton className="h-40 w-full max-w-3xl" />;
  }

  const used = usage?.serpapi_month_used ?? 0;
  const limit = usage?.serpapi_month_limit ?? 0;
  const pct = limit ? Math.min(100, Math.round((used / limit) * 100)) : 0;

  return (
    <div className="mx-auto max-w-4xl animate-fade-in space-y-6">
      <p className="text-sm text-muted-foreground">
        Find new businesses for a city and niche. Every Google Maps page uses one search from your monthly plan.
      </p>

      <Card className="gap-3 p-4" data-testid="serpapi-meter">
        <div className="flex items-baseline justify-between">
          <h2 className="text-base font-semibold">Google Maps searches this month</h2>
          <span className="text-sm tabular-nums text-muted-foreground">
            {limit ? `${used} of ${limit} used` : "—"}
          </span>
        </div>
        <div
          role="progressbar"
          aria-valuenow={pct}
          aria-valuemin={0}
          aria-valuemax={100}
          aria-label="Monthly search budget used"
          className="h-2 overflow-hidden rounded-full bg-muted"
        >
          <div
            className={pct >= 90 ? "h-full bg-destructive" : pct >= 70 ? "h-full bg-warning" : "h-full bg-primary"}
            style={{ width: `${pct}%` }}
          />
        </div>
        <p className="text-xs text-muted-foreground">Resets on the 1st of each month.</p>
      </Card>

      <ScheduledScrapes meId={me?.id} />
      <ScrapeHistory meId={me?.id} />
      <DuplicatesReview />
      <SystemHealth />
    </div>
  );
}
