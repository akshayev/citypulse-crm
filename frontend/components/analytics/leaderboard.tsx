"use client";

import * as React from "react";
import { useQueryClient } from "@tanstack/react-query";
import { ArrowDown, ArrowUp, Trophy } from "lucide-react";
import { toast } from "sonner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Skeleton } from "@/components/ui/skeleton";
import { Switch } from "@/components/ui/switch";
import {
  TEAM_SETTINGS_KEY,
  formatCount,
  formatInr,
  formatPct,
  setLeaderboardVisible,
  useLeaderboard,
  type LeaderRow,
} from "@/lib/analytics/data";
import type { DateRange } from "@/lib/analytics/range";
import { cn } from "@/lib/utils";
import { ChartCard } from "./charts";

type SortKey = "revenue" | "won" | "win_rate" | "calls" | "whatsapp" | "visits" | "positive" | "open_leads" | "overdue";

const COLUMNS: { key: SortKey; label: string; group: "results" | "effort" | "work" }[] = [
  { key: "won", label: "Won", group: "results" },
  { key: "revenue", label: "Revenue", group: "results" },
  { key: "win_rate", label: "Win rate", group: "results" },
  { key: "calls", label: "Calls", group: "effort" },
  { key: "whatsapp", label: "WhatsApp", group: "effort" },
  { key: "visits", label: "Visits", group: "effort" },
  { key: "positive", label: "Led somewhere", group: "effort" },
  { key: "open_leads", label: "Open", group: "work" },
  { key: "overdue", label: "Overdue", group: "work" },
];

function cell(r: LeaderRow, k: SortKey) {
  if (k === "revenue") return formatInr(r.revenue, true);
  if (k === "win_rate") return formatPct(r.win_rate);
  return formatCount(r[k]);
}

/**
 * The team ranking. Admins always see it and choose whether reps do too;
 * reps get here only when it's shared (the page decides).
 */
export function Leaderboard({
  range,
  isAdmin,
  meId,
  sharedWithReps,
  names,
}: {
  range: DateRange;
  isAdmin: boolean;
  meId: string | undefined;
  sharedWithReps: boolean;
  /** Admins: how the rest of the app names people (email when there's no name). */
  names?: Map<string, string>;
}) {
  const qc = useQueryClient();
  const { data, isLoading, isError, refetch, isPlaceholderData, isFetching } = useLeaderboard(range, true);
  const [sort, setSort] = React.useState<{ key: SortKey; desc: boolean }>({ key: "revenue", desc: true });
  const [saving, setSaving] = React.useState(false);

  const rows = React.useMemo(() => {
    if (!data) return [];
    const named = data.map((r) => (r.name === "Teammate" && names?.get(r.id) ? { ...r, name: names.get(r.id)! } : r));
    // Server order (revenue, wins, effort) is the default ranking.
    if (sort.key === "revenue" && sort.desc) return named;
    const v = (r: LeaderRow) => (r[sort.key] ?? -1) as number;
    return [...named].sort((a, b) => (sort.desc ? v(b) - v(a) : v(a) - v(b)) || a.name.localeCompare(b.name));
  }, [data, sort, names]);

  const toggleShare = async (on: boolean) => {
    setSaving(true);
    try {
      await setLeaderboardVisible(on);
      await qc.invalidateQueries({ queryKey: TEAM_SETTINGS_KEY });
      toast.success(on ? "Reps can now see the leaderboard." : "The leaderboard is now hidden from reps.");
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't change that.");
    } finally {
      setSaving(false);
    }
  };

  const sortBy = (key: SortKey) =>
    setSort((s) => (s.key === key ? { key, desc: !s.desc } : { key, desc: key !== "overdue" }));

  return (
    <ChartCard
      testId="leaderboard"
      title="Leaderboard"
      description={
        isAdmin
          ? sharedWithReps
            ? "Everyone on the team can see this."
            : "Only admins can see this."
          : "Your admin has shared this with the team."
      }
      action={
        isAdmin && (
          <div className="flex items-center gap-2">
            <Switch
              id="share-leaderboard"
              checked={sharedWithReps}
              disabled={saving}
              onCheckedChange={(v) => void toggleShare(v)}
            />
            <Label htmlFor="share-leaderboard" className="text-sm">
              Show to reps
            </Label>
          </div>
        )
      }
    >
      {isLoading ? (
        <Skeleton className="h-40 w-full" />
      ) : isError ? (
        <div className="flex items-center justify-between gap-2 text-sm text-muted-foreground">
          <span>Couldn&apos;t load the leaderboard.</span>
          <Button variant="outline" size="sm" onClick={() => refetch()}>
            Retry
          </Button>
        </div>
      ) : !rows.length ? (
        <p className="text-sm text-muted-foreground">No active teammates yet.</p>
      ) : (
        <div className={cn("transition-opacity", isPlaceholderData && isFetching && "opacity-60")}>
          {/* Desktop: sortable table */}
          <div className="hidden overflow-x-auto md:block">
            <table className="w-full text-sm" data-testid="leaderboard-table">
              <caption className="sr-only">Team leaderboard: results, effort and open work per person</caption>
              <thead>
                <tr className="text-[11px] text-muted-foreground">
                  <th />
                  <th />
                  <th colSpan={3} scope="colgroup" className="pb-1 text-right font-normal">
                    Results
                  </th>
                  <th colSpan={4} scope="colgroup" className="pb-1 text-right font-normal">
                    Effort
                  </th>
                  <th colSpan={2} scope="colgroup" className="pb-1 text-right font-normal">
                    Leads now
                  </th>
                </tr>
                <tr className="border-b text-xs text-muted-foreground">
                  <th scope="col" className="w-8 py-2 text-left font-medium">
                    #
                  </th>
                  <th scope="col" className="py-2 pr-3 text-left font-medium">
                    Name
                  </th>
                  {COLUMNS.map((c) => {
                    const active = sort.key === c.key;
                    return (
                      <th
                        key={c.key}
                        scope="col"
                        aria-sort={active ? (sort.desc ? "descending" : "ascending") : "none"}
                        className="py-2 pr-3 text-right font-medium"
                      >
                        <button
                          type="button"
                          onClick={() => sortBy(c.key)}
                          className={cn(
                            "inline-flex items-center gap-0.5 rounded hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring",
                            active && "text-foreground"
                          )}
                        >
                          {c.label}
                          {active && (sort.desc ? <ArrowDown className="size-3" /> : <ArrowUp className="size-3" />)}
                        </button>
                      </th>
                    );
                  })}
                </tr>
              </thead>
              <tbody className="tabular-nums">
                {rows.map((r, i) => {
                  const me = r.id === meId;
                  return (
                    <tr key={r.id} className={cn("border-b last:border-0", me && "bg-primary/5")} data-me={me || undefined}>
                      <td className="py-2 text-muted-foreground">{i + 1}</td>
                      <th scope="row" className="py-2 pr-3 text-left font-medium whitespace-nowrap">
                        <span className="inline-flex items-center gap-1.5">
                          {i === 0 && sort.key === "revenue" && sort.desc && r.revenue > 0 && (
                            <Trophy className="size-3.5 text-amber-500" aria-label="Top" />
                          )}
                          {r.name}
                          {me && <Badge variant="secondary">You</Badge>}
                        </span>
                      </th>
                      {COLUMNS.map((c) => (
                        <td
                          key={c.key}
                          className={cn(
                            "py-2 pr-3 text-right",
                            c.key === "overdue" && r.overdue > 0 && "font-medium text-destructive"
                          )}
                        >
                          {cell(r, c.key)}
                        </td>
                      ))}
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>

          {/* Phone: one card per person */}
          <ol className="space-y-2 md:hidden" data-testid="leaderboard-list">
            {rows.map((r, i) => {
              const me = r.id === meId;
              return (
                <li key={r.id} className={cn("rounded-lg border p-3", me && "border-primary/40 bg-primary/5")}>
                  <div className="flex items-baseline justify-between gap-2">
                    <p className="font-medium">
                      <span className="mr-1.5 text-muted-foreground tabular-nums">{i + 1}.</span>
                      {r.name} {me && <Badge variant="secondary">You</Badge>}
                    </p>
                    <p className="text-sm font-semibold tabular-nums">{formatInr(r.revenue, true)}</p>
                  </div>
                  <p className="mt-1 text-xs text-muted-foreground tabular-nums">
                    {formatCount(r.won)} won · {formatPct(r.win_rate)} win rate
                  </p>
                  <p className="text-xs text-muted-foreground tabular-nums">
                    {formatCount(r.calls)} calls · {formatCount(r.whatsapp)} WhatsApp · {formatCount(r.visits)} visits ·{" "}
                    {formatCount(r.positive)} led somewhere
                  </p>
                  <p className="text-xs text-muted-foreground tabular-nums">
                    {formatCount(r.open_leads)} open
                    {r.overdue > 0 && <span className="font-medium text-destructive"> · {formatCount(r.overdue)} overdue</span>}
                  </p>
                </li>
              );
            })}
          </ol>
        </div>
      )}
    </ChartCard>
  );
}
