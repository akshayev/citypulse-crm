"use client";

import { useState } from "react";
import { formatDistanceToNow } from "date-fns";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { CalendarClock, CheckCircle2, MinusCircle, RotateCw, XCircle } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { Spinner } from "@/components/ui/spinner";
import { type PipelineRun, STAGE, runReportParts } from "@/lib/pipeline";
import { useKanbanStore } from "@/store/kanban-store";
import { useTeamOptions } from "@/lib/team/data";
import { usePipelineRuns } from "./use-pipeline-runs";

const PAGE = 20;

/** Admin list of scrape runs with the Phase 1 run report and a re-run action. */
export function ScrapeHistory({ meId }: { meId?: string } = {}) {
  const queryClient = useQueryClient();
  const names = new Map(useTeamOptions(meId, true).map((o) => [o.id, o.isMe ? "you" : o.label]));
  const setActiveRunId = useKanbanStore((s) => s.setActiveRunId);
  const [limit, setLimit] = useState(PAGE);
  const { data: runs = [], isLoading, isError, refetch } = usePipelineRuns(limit);
  const [rerunning, setRerunning] = useState<string | null>(null);

  async function rerun(run: PipelineRun) {
    if (!run.city || !run.niche || rerunning) return;
    setRerunning(run.id);
    try {
      const res = await fetch("/api/scrape", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ city: run.city, niche: run.niche, target: run.target_count ?? 20 }),
      });
      const body = await res.json().catch(() => null);
      if (!res.ok) {
        toast.error(body?.detail || "Could not start scrape.");
        return;
      }
      queryClient.invalidateQueries({ queryKey: ["pipeline_runs"] });
      queryClient.invalidateQueries({ queryKey: ["api-usage"] });
      if (body?.run_id) setActiveRunId(body.run_id);
    } catch {
      toast.error("Connection failed.");
    } finally {
      setRerunning(null);
    }
  }

  return (
    <Card className="gap-0 p-0" data-testid="scrape-history">
      <div className="border-b px-4 py-3">
        <h2 className="text-base font-semibold">Scrape history</h2>
        <p className="text-sm text-muted-foreground">Each run brings only businesses that are new to the CRM.</p>
      </div>

      {isLoading ? (
        <div className="space-y-3 p-4">
          {[0, 1, 2].map((i) => (
            <Skeleton key={i} className="h-12 w-full" />
          ))}
        </div>
      ) : isError ? (
        <div className="p-8 text-center text-sm text-muted-foreground">
          <p>Couldn&apos;t load scrape history.</p>
          <Button variant="outline" size="sm" className="mt-3" onClick={() => refetch()}>
            Retry
          </Button>
        </div>
      ) : runs.length === 0 ? (
        <p className="p-8 text-center text-sm text-muted-foreground">
          No scrapes yet. Use “New scrape” to find your first businesses.
        </p>
      ) : (
        <ul className="divide-y">
          {runs.map((run) => {
            const stage = STAGE[run.status];
            return (
              <li key={run.id} className="flex flex-wrap items-start gap-x-4 gap-y-1 px-4 py-3" data-testid="run-row">
                <div className="min-w-0 flex-1 basis-64">
                  <div className="flex items-center gap-2">
                    {stage.active ? (
                      <Spinner className="size-4 shrink-0" />
                    ) : run.status === "done" ? (
                      <CheckCircle2 className="size-4 shrink-0 text-success" />
                    ) : run.status === "skipped" ? (
                      <MinusCircle className="size-4 shrink-0 text-muted-foreground" />
                    ) : (
                      <XCircle className="size-4 shrink-0 text-destructive" />
                    )}
                    <span className="truncate text-sm font-medium capitalize">
                      {run.niche || "—"} in {run.city || "—"}
                    </span>
                    <Badge
                      variant={run.status === "failed" ? "destructive" : run.status === "skipped" ? "outline" : "secondary"}
                      className="font-normal"
                    >
                      {stage.label.replace("…", "")}
                    </Badge>
                    {run.trigger === "schedule" && (
                      <Badge variant="outline" className="gap-1 font-normal" data-testid="run-scheduled">
                        <CalendarClock className="size-3" aria-hidden /> Scheduled
                      </Badge>
                    )}
                    {run.trigger === "retry" && (
                      <Badge variant="outline" className="font-normal">
                        Automatic retry
                      </Badge>
                    )}
                  </div>
                  {run.status === "done" && (
                    <p className="mt-1 text-xs text-muted-foreground" data-testid="run-report">
                      {runReportParts(run).join(" · ")}
                      {run.areas_used && run.areas_used.length > 0 && <> · areas: {run.areas_used.join(", ")}</>}
                    </p>
                  )}
                  {run.message && (
                    <p
                      className={`mt-0.5 text-xs ${run.status === "skipped" ? "text-muted-foreground" : "text-warning"}`}
                      data-testid={run.status === "skipped" ? "run-skip-reason" : undefined}
                    >
                      {run.message}
                    </p>
                  )}
                  {run.status === "failed" && run.error && (
                    <p className="mt-0.5 line-clamp-2 text-xs text-destructive">{run.error}</p>
                  )}
                </div>
                <div className="flex items-center gap-2 text-xs text-muted-foreground">
                  <span>
                    {formatDistanceToNow(new Date(run.started_at), { addSuffix: true })}
                    {run.created_by && names.get(run.created_by) && <> · by {names.get(run.created_by)}</>}
                  </span>
                  {!stage.active && run.city && run.niche && (
                    <Button
                      variant="ghost"
                      size="icon"
                      className="size-8"
                      onClick={() => rerun(run)}
                      disabled={rerunning !== null}
                      aria-label={`Scrape ${run.niche} in ${run.city} again`}
                      title="Scrape again (continues where the last run stopped)"
                    >
                      <RotateCw className={`size-4 ${rerunning === run.id ? "animate-spin" : ""}`} />
                    </Button>
                  )}
                </div>
              </li>
            );
          })}
        </ul>
      )}

      {runs.length >= limit && (
        <div className="border-t p-3 text-center">
          <Button variant="ghost" size="sm" onClick={() => setLimit((l) => l + PAGE)}>
            Show older runs
          </Button>
        </div>
      )}
    </Card>
  );
}
