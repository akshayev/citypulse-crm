"use client";

export const dynamic = "force-dynamic";

import { Button } from "@/components/ui/button";
import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import { useRole } from "@/lib/hooks/use-role";
import {
  BarChart3,
  Flame,
  Users,
  Zap,
  TrendingUp,
  AlertTriangle,
  Activity,
} from "lucide-react";

/**
 * Analytics (cost/quota/pipeline-health blocks are admin-only)
 * Shows total leads, leads by status, API usage, and budget meter.
 */
export default function AnalyticsPage() {
  const { isAdmin } = useRole();
  // Fetch leads for stats
  const {
    data: leads = [],
    isError: leadsError,
    refetch: refetchLeads,
  } = useQuery({
    queryKey: ["leads"],
    queryFn: async () => {
      const supabase = createClient();
      const { data } = await supabase
        .from("crm_leads")
        .select("id, heat_score, status");
      return data || [];
    },
  });

  // Fetch API usage
  const { data: usage } = useQuery({
    enabled: isAdmin,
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
    enabled: isAdmin,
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
    enabled: isAdmin,
    queryKey: ["dlq-status"],
    queryFn: async () => {
      const res = await fetch("/api/dlq/status");
      if (!res.ok) return null;
      return res.json();
    },
    refetchInterval: 30000,
  });

  const totalLeads = leads.length;
  const newLeads = leads.filter((l) => l.status === "new").length;
  const contactingLeads = leads.filter((l) => l.status === "contacting").length;
  const wonLeads = leads.filter((l) => l.status === "won").length;
  const lostLeads = leads.filter((l) => l.status === "lost").length;
  const avgHeatScore =
    totalLeads > 0
      ? Math.round(
          leads.reduce((sum, l) => sum + (l.heat_score || 0), 0) / totalLeads
        )
      : 0;

  const geminiUsage = usage?.gemini_calls || 0;
  const geminiLimit = usage?.gemini_limit || 50;
  const geminiPercent = Math.round((geminiUsage / geminiLimit) * 100);

  return (
    <div className="space-y-6 animate-fade-in">
      <p className="text-sm text-muted-foreground">Overview of your CRM performance and API usage.</p>

      {leadsError && (
        <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-4 text-sm text-muted-foreground flex items-center justify-between">
          <span>Couldn&apos;t load lead statistics, so the numbers below may be wrong.</span>
          <Button variant="outline" size="sm" onClick={() => refetchLeads()}>Retry</Button>
        </div>
      )}

      {/* Stats Grid */}
      <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
        <StatCard
          icon={Users}
          label="Total Leads"
          value={totalLeads}
          color="text-info"
        />
        <StatCard
          icon={Flame}
          label="Avg Heat Score"
          value={avgHeatScore}
          color="text-warning"
        />
        <StatCard
          icon={TrendingUp}
          label="Won Deals"
          value={wonLeads}
          color="text-success"
        />
        <StatCard
          icon={AlertTriangle}
          label="Lost"
          value={lostLeads}
          color="text-destructive"
        />
      </div>

      {/* Pipeline Breakdown */}
      <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-6">
        <h2 className="text-sm font-semibold text-foreground mb-4 flex items-center gap-2">
          <BarChart3 className="w-4 h-4 text-primary" />
          Pipeline Breakdown
        </h2>
        <div className="grid grid-cols-4 gap-4">
          <PipelineBar label="New" count={newLeads} total={totalLeads} color="bg-info" />
          <PipelineBar
            label="Contacting"
            count={contactingLeads}
            total={totalLeads}
            color="bg-warning"
          />
          <PipelineBar label="Won" count={wonLeads} total={totalLeads} color="bg-success" />
          <PipelineBar label="Lost" count={lostLeads} total={totalLeads} color="bg-destructive" />
        </div>
      </div>

      {/* Cost, quota and pipeline health are admin-only (engineering detail). */}
      {isAdmin && (
        <>
      {/* API Usage / FinOps Budget Meter */}
      <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-6">
        <h2 className="text-sm font-semibold text-foreground mb-4 flex items-center gap-2">
          <Zap className="w-4 h-4 text-primary" />
          API Budget (Today)
        </h2>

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
        <h2 className="text-sm font-semibold text-foreground mb-4 flex items-center gap-2">
          <Activity className="w-4 h-4 text-primary" />
          Pipeline Health (last {metrics?.window_days ?? 30} days)
        </h2>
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
        </>
      )}
    </div>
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

function StatCard({
  icon: Icon,
  label,
  value,
  color,
}: {
  icon: React.ComponentType<{ className?: string }>;
  label: string;
  value: number;
  color: string;
}) {
  return (
    <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-5">
      <div className="flex items-center gap-3">
        <div className={`p-2 rounded-lg bg-muted/50 ${color}`}>
          <Icon className="w-4 h-4" />
        </div>
        <div>
          <p className="text-2xl font-bold text-foreground">{value}</p>
          <p className="text-xs text-muted-foreground">{label}</p>
        </div>
      </div>
    </div>
  );
}

function PipelineBar({
  label,
  count,
  total,
  color,
}: {
  label: string;
  count: number;
  total: number;
  color: string;
}) {
  const percent = total > 0 ? Math.round((count / total) * 100) : 0;

  return (
    <div className="text-center">
      <p className="text-lg font-bold text-foreground">{count}</p>
      <p className="text-xs text-muted-foreground mb-2">{label}</p>
      <div className="h-1.5 bg-muted/50 rounded-full overflow-hidden">
        <div
          className={`h-full rounded-full ${color} transition-all duration-500`}
          style={{ width: `${percent}%` }}
        />
      </div>
      <p className="text-xs text-muted-foreground mt-1">{percent}%</p>
    </div>
  );
}
