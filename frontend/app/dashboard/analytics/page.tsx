"use client";

export const dynamic = "force-dynamic";

import { useMemo, useState } from "react";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { useTeamOptions } from "@/lib/team/data";
import { useSalesStats, useTeamSettings } from "@/lib/analytics/data";
import { formatRange, istToday, rangeFromParams, type DateRange } from "@/lib/analytics/range";
import {
  BandsCard,
  BreakdownCard,
  CountingRules,
  EffortCard,
  FunnelCard,
  LostReasonsCard,
  RangeToolbar,
  ResultsTrend,
  StatTiles,
} from "@/components/analytics/sections";
import { Leaderboard } from "@/components/analytics/leaderboard";
import { cn } from "@/lib/utils";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Sales analytics. Reps see their own numbers; admins see everyone or one
 * person. The range and person live in the URL (?from=&to=&who=).
 */
export default function AnalyticsPage() {
  const router = useRouter();
  const pathname = usePathname();
  const search = useSearchParams();
  const { user: me, loading: meLoading } = useCurrentUser();
  const isAdmin = me?.role === "admin";
  const [today] = useState(() => istToday());

  const range = useMemo(() => rangeFromParams(search.get("from"), search.get("to"), today), [search, today]);
  const whoParam = search.get("who");
  const who = isAdmin && whoParam && UUID.test(whoParam) ? whoParam : "all";
  const owner = isAdmin ? (who === "all" ? null : who) : (me?.id ?? null);

  const people = useTeamOptions(me?.id, isAdmin);
  const peopleNames = useMemo(() => new Map(people.map((p) => [p.id, p.label])), [people]);
  const personName = isAdmin
    ? who === "all"
      ? null
      : (people.find((p) => p.id === who)?.label ?? "this person")
    : "you";

  const stats = useSalesStats(range, owner, !!me);
  const settings = useTeamSettings();
  const shared = !!settings.data?.leaderboard_visible;

  const setParams = (patch: Record<string, string | null>) => {
    const p = new URLSearchParams(search.toString());
    for (const [k, v] of Object.entries(patch)) {
      if (v == null) p.delete(k);
      else p.set(k, v);
    }
    const qs = p.toString();
    router.replace(qs ? `${pathname}?${qs}` : pathname, { scroll: false });
  };
  const onRange = (r: DateRange) => setParams({ from: r.from, to: r.to });
  const onWho = (id: string) => setParams({ who: id === "all" ? null : id });

  const data = stats.data;
  const refreshing = stats.isPlaceholderData && stats.isFetching;

  return (
    <div className="mx-auto max-w-7xl animate-fade-in space-y-4" data-testid="analytics-page">
      <div className="space-y-3">
        <p className="text-sm text-muted-foreground" data-testid="analytics-scope">
          {meLoading
            ? " "
            : isAdmin
              ? who === "all"
                ? `The whole team, ${formatRange(range, today)}.`
                : `${personName}'s numbers, ${formatRange(range, today)}.`
              : `Your numbers, ${formatRange(range, today)}.`}
        </p>
        <RangeToolbar
          range={range}
          today={today}
          onRange={onRange}
          people={isAdmin ? people.map((p) => ({ id: p.id, label: p.isMe ? `${p.label} (you)` : p.label })) : undefined}
          who={who}
          onWho={onWho}
        />
      </div>

      {stats.isError && !data ? (
        <Card className="flex-row items-center justify-between gap-3 p-4 text-sm text-muted-foreground">
          <span>Couldn&apos;t load the numbers. {stats.error instanceof Error ? stats.error.message : ""}</span>
          <Button variant="outline" size="sm" onClick={() => stats.refetch()}>
            Retry
          </Button>
        </Card>
      ) : !data ? (
        <div className="space-y-4" aria-busy="true" aria-label="Loading analytics">
          <div className="grid grid-cols-2 gap-3 md:grid-cols-3 xl:grid-cols-6">
            {Array.from({ length: 6 }, (_, i) => (
              <Skeleton key={i} className="h-28" />
            ))}
          </div>
          <div className="grid gap-4 lg:grid-cols-2">
            <Skeleton className="h-64" />
            <Skeleton className="h-64" />
          </div>
        </div>
      ) : (
        <div
          className={cn("space-y-4 transition-opacity", refreshing && "opacity-60")}
          aria-busy={refreshing || undefined}
        >
          <StatTiles cur={data.kpis.current} prev={data.kpis.previous} range={range} today={today} />
          <div className="grid gap-4 lg:grid-cols-2">
            <ResultsTrend stats={data} today={today} />
            <FunnelCard stats={data} personName={personName} />
          </div>
          <div className="grid gap-4 lg:grid-cols-2">
            <BandsCard stats={data} />
            <LostReasonsCard stats={data} />
          </div>
          <div className="grid gap-4 lg:grid-cols-2">
            <BreakdownCard stats={data} />
            <EffortCard stats={data} today={today} />
          </div>
        </div>
      )}

      {me && (isAdmin || shared) && (
        <Leaderboard
          range={range}
          isAdmin={isAdmin}
          meId={me.id}
          sharedWithReps={shared}
          names={isAdmin ? peopleNames : undefined}
        />
      )}

      <CountingRules />
    </div>
  );
}
