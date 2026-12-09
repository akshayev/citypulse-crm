"use client";

import { useEffect, useRef } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { createRealtimeClient } from "@/lib/supabase/client";
import { runReportParts } from "@/lib/pipeline";
import { usePipelineRuns } from "./use-pipeline-runs";

/**
 * Mounted once in the dashboard layout: keeps scrape runs live (realtime) and
 * toasts when a run finishes, whichever page the user is on.
 */
export function RunsWatcher() {
  const queryClient = useQueryClient();
  const { data: runs = [] } = usePipelineRuns(6);
  const toasted = useRef<Set<string>>(new Set());
  const seeded = useRef(false);

  useEffect(() => {
    const { client: supabase, dispose } = createRealtimeClient();
    const channel = supabase
      .channel("pipeline_runs_realtime")
      .on(
        "postgres_changes",
        { event: "*", schema: "public", table: "pipeline_runs" },
        () => queryClient.invalidateQueries({ queryKey: ["pipeline_runs"] })
      )
      .subscribe();
    return () => {
      supabase.removeChannel(channel);
      dispose();
    };
  }, [queryClient]);

  // Toast when a run newly reaches done/failed. Seed the seen-set on the first
  // load so historical runs don't toast on mount.
  useEffect(() => {
    if (runs.length === 0) return;
    if (!seeded.current) {
      runs.forEach((r) => {
        if (r.status === "done" || r.status === "failed") toasted.current.add(r.id);
      });
      seeded.current = true;
      return;
    }
    for (const r of runs) {
      if ((r.status === "done" || r.status === "failed") && !toasted.current.has(r.id)) {
        toasted.current.add(r.id);
        const label = `${r.niche || "—"} in ${r.city || "—"}`;
        if (r.status === "done") {
          toast.success(`${label}: ${runReportParts(r).join(" · ")}`, {
            description: r.message || undefined,
          });
        } else {
          toast.error(`Scrape failed — ${label}`);
        }
      }
    }
  }, [runs]);

  return null;
}
