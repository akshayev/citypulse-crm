"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import type { PipelineRun } from "@/lib/pipeline";

/** Most recent scrape runs (RLS limits what each user sees). */
export function usePipelineRuns(limit = 6) {
  return useQuery<PipelineRun[]>({
    queryKey: ["pipeline_runs", limit],
    queryFn: async () => {
      const { data, error } = await createClient()
        .from("pipeline_runs")
        .select("*")
        .order("started_at", { ascending: false })
        .limit(limit);
      if (error) throw error;
      return data as PipelineRun[];
    },
  });
}
