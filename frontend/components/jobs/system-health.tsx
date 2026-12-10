"use client";

import { useQuery } from "@tanstack/react-query";
import { Activity, AlertTriangle, Zap } from "lucide-react";

/**
 * Scraping costs and health (admins only, on the Scrapes page): today's AI and
 * scraper budget, pipeline runs and the retry queue. Moved here from Analytics
 * in Phase 7 so Analytics is only about sales.
 */
export function SystemHealth() {
  const { data: usage } = useQuery({
    queryKey: ["api-usage"],
    queryFn: async () => {
      const res = await fetch("/api/usage");
      if (!res.ok) return null;
      return res.json();
    },
    refetchInterval: 30000,
  });

  // Pipeline observability metrics (funnel, cost, provider split)
  const { data: metrics } = useQuery({
    queryKey: ["pipeline-metrics"],
    queryFn: async () => {
      const res = await fetch("/api/metrics");
      if (!res.ok) return null;
      return res.json();
    },
    refetchInterval: 30000,
  });

  // Dead-letter queue health
  const { data: dlq } = useQuery({
    queryKey: ["dlq-status"],
    queryFn: async () => {
      const res = await fetch("/api/dlq/status");
      if (!res.ok) return null;
      return res.json();
    },
    refetchInterval: 30000,
  });

  const geminiUsage = usage?.gemini_calls || 0;
  const geminiLimit = usage?.gemini_limit || 50;
  const geminiPercent = Math.round((geminiUsage / geminiLimit) * 100);

  return (
    <section aria-labelledby="system-health-title" className="space-y-4" data-testid="system-health">
      <h2 id="system-health-title" className="text-base font-semibold">
        Scraping costs and health
      </h2>
        {/* API Usage / FinOps Budget Meter */}
        <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-6">
          <h3 className="text-sm font-semibold text-foreground mb-4 flex items-center gap-2">
            <Zap className="w-4 h-4 text-primary" />
            API Budget (Today)
          </h3>

          <div className="space-y-4">
            {/* Gemini Usage */}
            <div>
              <div className="flex justify-between text-xs mb-1.5">
                <span className="text-muted-foreground">Gemini AI Calls</span>
                <span className="text-foreground font-mono">
                  {geminiUsage}/{geminiLimit}
                </span>
              </div>
              <div className="h-2.5 bg-muted/50 rounded-full overflow-hidden">
                <div
                  className={`h-full rounded-full transition-all duration-500 ${
                    geminiPercent >= 90
                      ? "bg-destructive"
                      : geminiPercent >= 70
                      ? "bg-warning"
                      : "bg-primary"
                  }`}
                  style={{ width: `${Math.min(geminiPercent, 100)}%` }}
                />
              </div>
              {geminiPercent >= 90 && (
                <p className="text-xs text-destructive mt-1.5 flex items-center gap-1">
                  <AlertTriangle className="w-3 h-3" />
                  {geminiPercent >= 100
                    ? "Quota exhausted — AI features disabled"
                    : "Approaching daily limit"}
                </p>
              )}
            </div>

            {/* Scraper Usage */}
            <div>
              <div className="flex justify-between text-xs mb-1.5">
                <span className="text-muted-foreground">Scraper Runs</span>
                <span className="text-foreground font-mono">
                  {usage?.scraper_runs || 0}/{usage?.scraper_limit || 20}
                </span>
              </div>
              <div className="h-2.5 bg-muted/50 rounded-full overflow-hidden">
                <div
                  className="h-full rounded-full bg-primary transition-all duration-500"
                  style={{
                    width: `${Math.min(
                      ((usage?.scraper_runs || 0) / (usage?.scraper_limit || 20)) *
                        100,
                      100
                    )}%`,
                  }}
                />
              </div>
            </div>
          </div>
        </div>

        {/* Pipeline Health / Observability (last N days) */}
        <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-6">
          <h3 className="text-sm font-semibold text-foreground mb-4 flex items-center gap-2">
            <Activity className="w-4 h-4 text-primary" />
            Pipeline Health (last {metrics?.window_days ?? 30} days)
          </h3>
          <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-5 gap-4">
            <MiniStat
              label="Pipeline Runs"
              value={`${metrics?.totals?.runs ?? 0}`}
              sub={`${metrics?.totals?.runs_failed ?? 0} failed`}
            />
            <MiniStat
              label="Bronze → Silver"
              value={`${metrics?.funnel?.bronze_to_silver_pct ?? 0}%`}
              sub={`${metrics?.totals?.silver ?? 0} / ${metrics?.totals?.bronze ?? 0}`}
            />
            <MiniStat
              label="Silver → Gold"
              value={`${metrics?.funnel?.silver_to_gold_pct ?? 0}%`}
              sub={`${metrics?.totals?.gold ?? 0} leads`}
            />
            <MiniStat
              label="LLM Cost"
              value={`$${(Number(metrics?.totals?.llm_cost_usd) || 0).toFixed(4)}`}
              sub={`$${metrics?.cost_per_1k_leads_usd ?? 0} / 1k leads`}
            />
            <MiniStat
              label="Gemini / Groq"
              value={`${metrics?.provider_split?.gemini_pct ?? 0}% / ${metrics?.provider_split?.groq_pct ?? 0}%`}
              sub={`${metrics?.totals?.gemini_calls ?? 0} + ${metrics?.totals?.groq_calls ?? 0} calls`}
            />
          </div>
          <div className="mt-4 flex flex-wrap gap-x-6 gap-y-1 text-xs text-muted-foreground">
            <span>
              DNC blocked:{" "}
              <b className="text-foreground">{metrics?.totals?.blocked ?? 0}</b>
            </span>
            <span>
              DQ rejected:{" "}
              <b className="text-foreground">{metrics?.totals?.dq_failed ?? 0}</b>
            </span>
            <span>
              DLQ pending:{" "}
              <b className="text-warning">{dlq?.by_status?.pending ?? 0}</b>
            </span>
            <span>
              DLQ retrying:{" "}
              <b className="text-info">{dlq?.by_status?.retrying ?? 0}</b>
            </span>
            <span>
              DLQ failed: <b className="text-destructive">{dlq?.by_status?.failed ?? 0}</b>
            </span>
            <span>
              DLQ resolved:{" "}
              <b className="text-success">{dlq?.by_status?.resolved ?? 0}</b>
            </span>
          </div>
        </div>
    </section>
  );
}

function MiniStat({
  label,
  value,
  sub,
}: {
  label: string;
  value: string;
  sub?: string;
}) {
  return (
    <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-4">
      <p className="text-lg font-bold text-foreground">{value}</p>
      <p className="text-xs text-muted-foreground">{label}</p>
      {sub && <p className="text-[10px] text-muted-foreground mt-0.5">{sub}</p>}
    </div>
  );
}

