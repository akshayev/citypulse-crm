/** Shared pipeline-run types + stage metadata (used by Active Jobs + progress overlay). */

export type RunStatus =
  | "queued"
  | "bronze"
  | "silver"
  | "gold"
  | "done"
  | "failed"
  // A scheduled run that didn't start (budget reserve, daily limit, backend asleep).
  | "skipped";

export type RunTrigger = "manual" | "schedule" | "retry";

export interface PipelineRun {
  id: string;
  city: string | null;
  niche: string | null;
  status: RunStatus;
  bronze_count: number;
  silver_count: number;
  gold_count: number;
  llm_cost_usd?: number | null;
  error: string | null;
  // Phase 1 run report (smart scraping)
  target_count?: number | null;
  new_count?: number | null;
  existing_count?: number | null;
  rejected_count?: number | null;
  dnc_count?: number | null;
  duplicate_count?: number | null;
  possible_duplicate_count?: number | null;
  searches_used?: number | null;
  areas_used?: string[] | null;
  exhausted?: boolean | null;
  message?: string | null;
  // Phase 8: what started the run, and who.
  trigger?: RunTrigger | null;
  schedule_id?: string | null;
  created_by?: string | null;
  started_at: string;
  finished_at: string | null;
}

export const STAGE: Record<
  RunStatus,
  { label: string; cls: string; active: boolean; pct: number }
> = {
  queued: { label: "Queued", cls: "text-muted-foreground", active: true, pct: 8 },
  bronze: { label: "Scraping…", cls: "text-info", active: true, pct: 30 },
  silver: { label: "Cleaning…", cls: "text-info", active: true, pct: 60 },
  gold: { label: "Scoring…", cls: "text-warning", active: true, pct: 85 },
  done: { label: "Done", cls: "text-success", active: false, pct: 100 },
  failed: { label: "Failed", cls: "text-danger", active: false, pct: 100 },
  skipped: { label: "Skipped", cls: "text-muted-foreground", active: false, pct: 100 },
};

/** Ordered steps for the progress stepper (Bronze → Silver → Gold → Done). */
export const STEPPER: { key: RunStatus; label: string }[] = [
  { key: "bronze", label: "Scrape" },
  { key: "silver", label: "Clean" },
  { key: "gold", label: "Score" },
  { key: "done", label: "Done" },
];

/** Monotonic stage index for comparing progress (failed = -1). */
export const STAGE_INDEX: Record<RunStatus, number> = {
  queued: 0,
  bronze: 1,
  silver: 2,
  gold: 3,
  done: 4,
  failed: -1,
  skipped: -1,
};

/**
 * Plain-language run report: "18 new · 12 already in CRM · 3 rejected/DNC ·
 * 2 duplicates · 1 to review · 2 searches". Zero parts are left out.
 */
export function runReportParts(run: PipelineRun): string[] {
  const parts: string[] = [];
  const n = (v?: number | null) => v ?? 0;
  parts.push(`${n(run.new_count ?? run.bronze_count)} new`);
  if (n(run.existing_count)) parts.push(`${n(run.existing_count)} already in CRM`);
  const blocked = n(run.rejected_count) + n(run.dnc_count);
  if (blocked) parts.push(`${blocked} rejected/DNC`);
  if (n(run.duplicate_count))
    parts.push(`${n(run.duplicate_count)} duplicate${n(run.duplicate_count) === 1 ? "" : "s"}`);
  if (n(run.possible_duplicate_count))
    parts.push(`${n(run.possible_duplicate_count)} to review`);
  if (run.searches_used != null)
    parts.push(`${run.searches_used} search${run.searches_used === 1 ? "" : "es"}`);
  return parts;
}
