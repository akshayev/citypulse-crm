"use client";

import { Radar } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { STAGE } from "@/lib/pipeline";
import { useKanbanStore } from "@/store/kanban-store";
import { usePipelineRuns } from "./use-pipeline-runs";

/** "1 scrape running…" — opens the progress dialog. Renders nothing when idle. */
export function RunningChip() {
  const { data: runs = [] } = usePipelineRuns(6);
  const setActiveRunId = useKanbanStore((s) => s.setActiveRunId);
  const active = runs.filter((r) => STAGE[r.status]?.active);
  if (active.length === 0) return null;
  const first = active[0];

  return (
    <Button
      variant="outline"
      size="sm"
      onClick={() => setActiveRunId(first.id)}
      className="border-primary/30 bg-primary/5 text-primary hover:bg-primary/10"
      data-testid="running-chip"
    >
      <Spinner className="size-3.5" />
      <Radar className="size-3.5" />
      {active.length} scrape{active.length === 1 ? "" : "s"} running · {STAGE[first.status].label.replace("…", "")}
    </Button>
  );
}
