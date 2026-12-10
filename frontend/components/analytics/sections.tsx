"use client";

import * as React from "react";
import Link from "next/link";
import { ArrowDownRight, ArrowUpRight, Minus } from "lucide-react";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { stageOf, type LeadStatus } from "@/lib/leads/stages";
import { lostReasonLabel } from "@/lib/leads/outcomes";
import {
  PRESETS,
  formatDay,
  formatRange,
  presetOf,
  presetRange,
  previousRange,
  rangeProblem,
  type DateRange,
  type Preset,
} from "@/lib/analytics/range";
import {
  formatCount,
  formatInr,
  formatPct,
  type BreakdownRow,
  type Kpis,
  type SalesStats,
} from "@/lib/analytics/data";
import { cn } from "@/lib/utils";
import { BarList, ChartCard, ColumnChart, DataTable, SegmentedBar, type Column } from "./charts";

const selectClass =
  "h-9 rounded-md border border-input bg-background px-3 text-sm outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

/** Chart colours for the open stages (light/dark steps live in globals.css). */
const STAGE_VIZ: Record<string, { color: string; ink: "light" | "dark" }> = {
  new: { color: "var(--viz-stage-new)", ink: "light" },
  contacted: { color: "var(--viz-stage-contacted)", ink: "dark" },
  interested: { color: "var(--viz-stage-interested)", ink: "light" },
  proposal: { color: "var(--viz-stage-proposal)", ink: "dark" },
  negotiating: { color: "var(--viz-stage-negotiating)", ink: "light" },
};

// ---- toolbar -----------------------------------------------------------------

export function RangeToolbar({
  range,
  today,
  onRange,
  people,
  who,
  onWho,
}: {
  range: DateRange;
  today: string;
  onRange: (r: DateRange) => void;
  /** Admins only: the Person picker. */
  people?: { id: string; label: string }[];
  who: string;
  onWho: (id: string) => void;
}) {
  const preset = presetOf(range, today);
  const [customOpen, setCustomOpen] = React.useState(false);
  const showCustom = customOpen || preset === "custom";

  const choose = (p: Preset) => {
    if (p === "custom") {
      setCustomOpen(true);
      return;
    }
    setCustomOpen(false);
    onRange(presetRange(p, today));
  };

  return (
    <div className="flex flex-wrap items-end gap-2" data-testid="analytics-toolbar">
      <div role="group" aria-label="Date range" className="hidden gap-1 rounded-lg bg-muted p-1 md:inline-flex">
        {[...PRESETS, { id: "custom" as const, label: "Custom" }].map((p) => {
          const on = p.id === "custom" ? showCustom : !showCustom && preset === p.id;
          return (
            <button
              key={p.id}
              type="button"
              aria-pressed={on}
              onClick={() => choose(p.id)}
              className={cn(
                "rounded-md px-2.5 py-1 text-sm whitespace-nowrap transition-colors",
                on ? "bg-card font-medium shadow-sm" : "text-muted-foreground hover:text-foreground"
              )}
            >
              {p.label}
            </button>
          );
        })}
      </div>
      <div className="md:hidden">
        <Label htmlFor="range-preset" className="sr-only">
          Date range
        </Label>
        <select
          id="range-preset"
          className={selectClass}
          value={showCustom ? "custom" : preset}
          onChange={(e) => choose(e.target.value as Preset)}
        >
          {PRESETS.map((p) => (
            <option key={p.id} value={p.id}>
              {p.label}
            </option>
          ))}
          <option value="custom">Custom…</option>
        </select>
      </div>
      {showCustom && <CustomRange key={`${range.from}:${range.to}`} range={range} onRange={onRange} />}
      {people && (
        <div>
          <Label htmlFor="analytics-person" className="sr-only">
            Person
          </Label>
          <select
            id="analytics-person"
            className={cn(selectClass, "max-w-[14rem]")}
            value={who}
            onChange={(e) => onWho(e.target.value)}
          >
            <option value="all">Everyone</option>
            {people.map((p) => (
              <option key={p.id} value={p.id}>
                {p.label}
              </option>
            ))}
          </select>
        </div>
      )}
    </div>
  );
}

function CustomRange({ range, onRange }: { range: DateRange; onRange: (r: DateRange) => void }) {
  const [draft, setDraft] = React.useState(range);
  const problem = rangeProblem(draft);
  const update = (patch: Partial<DateRange>) => {
    const next = { ...draft, ...patch };
    setDraft(next);
    if (!rangeProblem(next)) onRange(next);
  };
  return (
    <div className="flex flex-wrap items-end gap-2">
      <div className="grid gap-1">
        <Label htmlFor="range-from" className="text-xs text-muted-foreground">
          From
        </Label>
        <Input id="range-from" type="date" className="h-9 w-auto" value={draft.from} max={draft.to} onChange={(e) => update({ from: e.target.value })} />
      </div>
      <div className="grid gap-1">
        <Label htmlFor="range-to" className="text-xs text-muted-foreground">
          To
        </Label>
        <Input id="range-to" type="date" className="h-9 w-auto" value={draft.to} min={draft.from} onChange={(e) => update({ to: e.target.value })} />
      </div>
      {problem && (
        <p role="alert" className="pb-2 text-xs text-destructive">
          {problem}
        </p>
      )}
    </div>
  );
}

// ---- headline tiles ----------------------------------------------------------

type DeltaKind = "count" | "money" | "rate" | "days";

function delta(cur: number | null, prev: number | null, kind: DeltaKind) {
  if (cur == null || prev == null) return null;
  if (kind === "rate") {
    const pts = Math.round((cur - prev) * 100);
    return { dir: Math.sign(pts), text: pts === 0 ? "No change" : `${Math.abs(pts)} pts` };
  }
  if (prev === 0) return null;
  const pct = Math.round(((cur - prev) / prev) * 100);
  return { dir: Math.sign(pct), text: pct === 0 ? "No change" : `${Math.abs(pct)}%` };
}

function Tile({
  label,
  value,
  cur,
  prev,
  kind,
  lowerIsBetter,
  sub,
  testId,
}: {
  label: string;
  value: string;
  cur: number | null;
  prev: number | null;
  kind: DeltaKind;
  lowerIsBetter?: boolean;
  sub?: string;
  testId: string;
}) {
  const d = delta(cur, prev, kind);
  const good = d && d.dir !== 0 ? (d.dir > 0) !== !!lowerIsBetter : null;
  const Icon = !d || d.dir === 0 ? Minus : d.dir > 0 ? ArrowUpRight : ArrowDownRight;
  return (
    <Card className="gap-1 p-4" data-testid={testId}>
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="text-2xl font-semibold tracking-tight" data-testid={`${testId}-value`}>
        {value}
      </p>
      <p
        className={cn(
          "flex items-center gap-1 text-xs",
          good === true && "text-success",
          good === false && "text-destructive",
          good === null && "text-muted-foreground"
        )}
      >
        {d ? (
          <>
            <Icon className="size-3.5" aria-hidden />
            <span>{d.text}</span>
            <span className="sr-only">
              {d.dir > 0 ? " up" : d.dir < 0 ? " down" : ""} compared with the previous period
            </span>
          </>
        ) : (
          <span title="Nothing to compare with in the previous period">—</span>
        )}
      </p>
      {sub && <p className="text-xs text-muted-foreground">{sub}</p>}
    </Card>
  );
}

export function StatTiles({ cur, prev, range, today }: { cur: Kpis; prev: Kpis; range: DateRange; today: string }) {
  return (
    <section aria-label="Headline numbers" className="space-y-2">
      <div className="grid grid-cols-2 gap-3 md:grid-cols-3 xl:grid-cols-6">
        <Tile testId="kpi-won" label="Deals won" value={formatCount(cur.won)} cur={cur.won} prev={prev.won} kind="count" sub={`${formatCount(cur.lost)} lost`} />
        <Tile testId="kpi-revenue" label="Revenue won" value={formatInr(cur.revenue, true)} cur={cur.revenue} prev={prev.revenue} kind="money" />
        <Tile
          testId="kpi-win-rate"
          label="Win rate"
          value={formatPct(cur.win_rate)}
          cur={cur.win_rate}
          prev={prev.win_rate}
          kind="rate"
          sub={cur.win_rate == null ? "Nothing closed yet" : `of ${formatCount(cur.won + cur.lost)} closed`}
        />
        <Tile
          testId="kpi-avg-deal"
          label="Average deal"
          value={cur.avg_deal == null ? "—" : formatInr(cur.avg_deal, true)}
          cur={cur.avg_deal}
          prev={prev.avg_deal}
          kind="money"
        />
        <Tile
          testId="kpi-attempts"
          label="Contact attempts"
          value={formatCount(cur.attempts)}
          cur={cur.attempts}
          prev={prev.attempts}
          kind="count"
          sub={`${formatCount(cur.positive)} led somewhere`}
        />
        <Tile
          testId="kpi-days"
          label="Days to close a win"
          value={cur.avg_days_to_close == null ? "—" : String(cur.avg_days_to_close)}
          cur={cur.avg_days_to_close}
          prev={prev.avg_days_to_close}
          kind="days"
          lowerIsBetter
          sub="average, from first seen"
        />
      </div>
      <p className="text-xs text-muted-foreground">
        Changes compare with {formatRange(previousRange(range), today)}.
      </p>
    </section>
  );
}

// ---- trend -------------------------------------------------------------------

function bucketLabels(start: string, unit: "day" | "week", today: string) {
  const short = formatDay(start, today);
  return { label: short.replace(/ \d{4}$/, ""), title: unit === "week" ? `Week of ${short}` : short };
}

export function ResultsTrend({ stats, today }: { stats: SalesStats; today: string }) {
  const [measure, setMeasure] = React.useState<"won" | "revenue">("won");
  const anyWins = stats.trend.some((t) => t.won > 0);
  const data: Column[] = stats.trend.map((t) => ({
    key: t.start,
    ...bucketLabels(t.start, stats.unit, today),
    values: [measure === "won" ? t.won : t.revenue],
  }));
  const fmt = measure === "won" ? (n: number) => formatCount(n) : (n: number) => formatInr(n, true);
  return (
    <ChartCard
      testId="chart-trend"
      title={measure === "won" ? "Deals won" : "Revenue won"}
      description={stats.unit === "week" ? "Per week (Monday to Sunday)" : "Per day"}
      action={
        <div role="group" aria-label="Show" className="inline-flex gap-1 rounded-lg bg-muted p-1">
          {(["won", "revenue"] as const).map((m) => (
            <button
              key={m}
              type="button"
              aria-pressed={measure === m}
              onClick={() => setMeasure(m)}
              className={cn(
                "rounded-md px-2.5 py-0.5 text-xs transition-colors",
                measure === m ? "bg-card font-medium shadow-sm" : "text-muted-foreground hover:text-foreground"
              )}
            >
              {m === "won" ? "Deals" : "Revenue"}
            </button>
          ))}
        </div>
      }
      table={
        <DataTable
          caption="Deals and revenue won over time"
          head={[stats.unit === "week" ? "Week of" : "Day", "Deals won", "Revenue"]}
          rows={stats.trend.map((t) => [formatDay(t.start, today), t.won, formatInr(t.revenue)])}
        />
      }
    >
      {anyWins ? (
        <ColumnChart
          data={data}
          series={[{ label: measure === "won" ? "Deals won" : "Revenue", color: "var(--viz-accent)" }]}
          format={fmt}
          ariaLabel={measure === "won" ? "Deals won over time" : "Revenue won over time"}
        />
      ) : (
        <EmptyNote>No deals closed in this range yet.</EmptyNote>
      )}
    </ChartCard>
  );
}

export function EmptyNote({ children }: { children: React.ReactNode }) {
  return (
    <p className="flex min-h-24 items-center justify-center rounded-lg border border-dashed text-center text-sm text-muted-foreground">
      {children}
    </p>
  );
}

// ---- funnel and pipeline -------------------------------------------------------

export function FunnelCard({ stats, personName }: { stats: SalesStats; personName: string | null }) {
  const start = stats.funnel[0]?.n ?? 0;
  const label = (s: LeadStatus) => stageOf(s).label;
  // The step where the biggest share of leads stopped.
  let worst: { from: LeadStatus; to: LeadStatus; kept: number; of: number } | null = null;
  for (let i = 1; i < stats.funnel.length; i++) {
    const a = stats.funnel[i - 1];
    const b = stats.funnel[i];
    if (a.n === 0) continue;
    if (!worst || b.n / a.n < worst.kept / worst.of) worst = { from: a.stage, to: b.stage, kept: b.n, of: a.n };
  }
  return (
    <ChartCard
      testId="chart-funnel"
      title="How far leads get"
      description={
        start === 0
          ? "Leads that came in during this range, and the stage they reached."
          : `The ${formatCount(start)} leads ${personName ? `assigned to ${personName}` : "that came in"} during this range, and the furthest stage each reached.`
      }
      table={
        <DataTable
          caption="Funnel: leads reaching each stage"
          head={["Stage", "Reached", "% of start"]}
          rows={stats.funnel.map((f) => [label(f.stage), f.n, start ? `${Math.round((f.n / start) * 100)}%` : "—"])}
        />
      }
    >
      {start === 0 ? (
        <EmptyNote>No new leads came in during this range.</EmptyNote>
      ) : (
        <>
          <BarList
            ariaLabel="Leads reaching each stage"
            max={start}
            rows={stats.funnel.map((f) => ({
              key: f.stage,
              name: label(f.stage),
              label: label(f.stage),
              value: f.n,
              display: formatCount(f.n),
              detail: [`${Math.round((f.n / start) * 100)}% of the ${formatCount(start)} leads`],
            }))}
          />
          {worst && worst.kept < worst.of && (
            <p className="text-xs text-muted-foreground" data-testid="funnel-drop">
              Biggest drop: <span className="font-medium text-foreground">{label(worst.from)} → {label(worst.to)}</span> ({formatCount(worst.kept)} of {formatCount(worst.of)} moved on).
            </p>
          )}
        </>
      )}
      <div className="space-y-2 border-t pt-3">
        <h3 className="text-xs font-medium">Open pipeline now</h3>
        <SegmentedBar
          ariaLabel="Open leads by stage, right now"
          parts={stats.pipeline.map((p) => ({
            key: p.stage,
            label: label(p.stage),
            value: p.n,
            ...STAGE_VIZ[p.stage],
          }))}
        />
      </div>
    </ChartCard>
  );
}

// ---- win rate by heat, lost reasons --------------------------------------------

const BAND_LABEL = { hot: "Hot (70+)", warm: "Warm (40–69)", cold: "Cold (under 40)" } as const;

export function BandsCard({ stats }: { stats: SalesStats }) {
  const anyClosed = stats.bands.some((b) => b.won + b.lost > 0);
  return (
    <ChartCard
      testId="chart-bands"
      title="Win rate by heat score"
      description="Of the leads closed in this range: won ÷ (won + lost)."
      table={
        <DataTable
          caption="Win rate by heat score"
          head={["Heat score", "Won", "Lost", "Win rate"]}
          rows={stats.bands.map((b) => [BAND_LABEL[b.band], b.won, b.lost, formatPct(b.win_rate)])}
        />
      }
    >
      {anyClosed ? (
        <BarList
          ariaLabel="Win rate by heat score"
          max={100}
          rows={stats.bands.map((b) => ({
            key: b.band,
            name: BAND_LABEL[b.band],
            label: BAND_LABEL[b.band],
            value: b.win_rate == null ? 0 : Math.round(b.win_rate * 100),
            display: formatPct(b.win_rate),
            detail: [`${b.won} won, ${b.lost} lost`],
          }))}
        />
      ) : (
        <EmptyNote>No deals closed in this range yet.</EmptyNote>
      )}
    </ChartCard>
  );
}

export function LostReasonsCard({ stats }: { stats: SalesStats }) {
  const total = stats.lost_reasons.reduce((a, r) => a + r.n, 0);
  return (
    <ChartCard
      testId="chart-lost"
      title="Why we lose"
      description={total ? `${formatCount(total)} leads lost in this range.` : "Reasons given when leads were lost."}
      table={
        total ? (
          <DataTable
            caption="Lost leads by reason"
            head={["Reason", "Leads", "Share"]}
            rows={stats.lost_reasons.map((r) => [lostReasonLabel(r.reason), r.n, `${Math.round((r.n / total) * 100)}%`])}
          />
        ) : undefined
      }
    >
      {total ? (
        <BarList
          ariaLabel="Lost leads by reason"
          rows={stats.lost_reasons.map((r) => ({
            key: r.reason,
            name: lostReasonLabel(r.reason),
            label: lostReasonLabel(r.reason),
            value: r.n,
            display: formatCount(r.n),
            detail: [`${Math.round((r.n / total) * 100)}% of lost leads`],
          }))}
        />
      ) : (
        <EmptyNote>No leads lost in this range.</EmptyNote>
      )}
    </ChartCard>
  );
}

// ---- cities / niches -----------------------------------------------------------

export function BreakdownCard({ stats }: { stats: SalesStats }) {
  return (
    <ChartCard
      testId="chart-breakdown"
      title="Where deals come from"
      description="Open leads plus deals closed in this range; top 10 by revenue."
    >
      <Tabs defaultValue="city">
        <TabsList>
          <TabsTrigger value="city">Cities</TabsTrigger>
          <TabsTrigger value="niche">Niches</TabsTrigger>
        </TabsList>
        <TabsContent value="city">
          <BreakdownTable rows={stats.cities} dim="city" />
        </TabsContent>
        <TabsContent value="niche">
          <BreakdownTable rows={stats.niches} dim="niche" />
        </TabsContent>
      </Tabs>
    </ChartCard>
  );
}

function BreakdownTable({ rows, dim }: { rows: BreakdownRow[]; dim: "city" | "niche" }) {
  if (!rows.length) return <EmptyNote>No leads here yet.</EmptyNote>;
  const linkable = (r: BreakdownRow) => !r.other && r.name !== "Unknown";
  return (
    <div className="overflow-x-auto">
      <table className="w-full text-sm" data-testid={`breakdown-${dim}`}>
        <caption className="sr-only">{dim === "city" ? "Leads and deals by city" : "Leads and deals by niche"}</caption>
        <thead>
          <tr className="border-b text-xs text-muted-foreground">
            <th scope="col" className="py-2 pr-3 text-left font-medium">
              {dim === "city" ? "City" : "Niche"}
            </th>
            <th scope="col" className="py-2 pr-3 text-right font-medium">Leads</th>
            <th scope="col" className="py-2 pr-3 text-right font-medium">Won</th>
            <th scope="col" className="py-2 pr-3 text-right font-medium">Win rate</th>
            <th scope="col" className="py-2 text-right font-medium">Revenue</th>
          </tr>
        </thead>
        <tbody className="tabular-nums">
          {rows.map((r) => (
            <tr key={`${r.other}-${r.name}`} className="border-b last:border-0">
              <th scope="row" className="max-w-[10rem] truncate py-2 pr-3 text-left font-normal">
                {linkable(r) ? (
                  <Link
                    href={`/dashboard/leads?${dim}=${encodeURIComponent(r.name)}`}
                    className="underline-offset-2 hover:underline focus-visible:underline"
                    title={`Open ${r.name} leads`}
                  >
                    {r.name}
                  </Link>
                ) : (
                  <span className="text-muted-foreground">{r.other ? "Everything else" : r.name}</span>
                )}
              </th>
              <td className="py-2 pr-3 text-right">{formatCount(r.leads)}</td>
              <td className="py-2 pr-3 text-right">{formatCount(r.won)}</td>
              <td className="py-2 pr-3 text-right">{formatPct(r.win_rate)}</td>
              <td className="py-2 text-right">{formatInr(r.revenue, true)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

// ---- effort ---------------------------------------------------------------------

const EFFORT_SERIES = [
  { label: "Calls", color: "var(--viz-series-1)" },
  { label: "WhatsApp", color: "var(--viz-series-2)" },
  { label: "Visits", color: "var(--viz-series-3)" },
];

export function EffortCard({ stats, today }: { stats: SalesStats; today: string }) {
  const e = stats.effort;
  const rate = (pos: number, n: number) => (n ? ` (${Math.round((pos / n) * 100)}%)` : "");
  const figures = [
    { label: "Calls", n: e.calls, sub: `${formatCount(e.calls_positive)} led somewhere${rate(e.calls_positive, e.calls)}` },
    { label: "WhatsApp", n: e.whatsapp, sub: `${formatCount(e.whatsapp_positive)} led somewhere${rate(e.whatsapp_positive, e.whatsapp)}` },
    { label: "Visits", n: e.visits, sub: `${formatCount(e.visits_positive)} led somewhere${rate(e.visits_positive, e.visits)}` },
    { label: "Check-ins", n: e.checkins, sub: `${formatCount(e.checkins_verified)} at the shop${rate(e.checkins_verified, e.checkins)}` },
  ];
  const anyEffort = stats.trend.some((t) => t.calls + t.whatsapp + t.visits > 0);
  return (
    <ChartCard
      testId="chart-effort"
      title="Effort"
      description="Calls, WhatsApp messages and visits logged in this range. “Led somewhere” = the shop was interested or the lead moved past Contacted."
      table={
        <DataTable
          caption="Contact attempts over time"
          head={[stats.unit === "week" ? "Week of" : "Day", "Calls", "WhatsApp", "Visits"]}
          rows={stats.trend.map((t) => [formatDay(t.start, today), t.calls, t.whatsapp, t.visits])}
        />
      }
    >
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        {figures.map((f) => (
          <div key={f.label} className="rounded-lg bg-muted/50 p-3" data-testid={`effort-${f.label.toLowerCase()}`}>
            <dt className="text-xs text-muted-foreground">{f.label}</dt>
            <dd className="text-xl font-semibold">{formatCount(f.n)}</dd>
            <dd className="text-[11px] text-muted-foreground">{f.sub}</dd>
          </div>
        ))}
      </dl>
      {anyEffort ? (
        <ColumnChart
          height={120}
          series={EFFORT_SERIES}
          format={formatCount}
          ariaLabel="Contact attempts over time"
          data={stats.trend.map((t) => ({
            key: t.start,
            ...bucketLabels(t.start, stats.unit, today),
            values: [t.calls, t.whatsapp, t.visits],
          }))}
        />
      ) : (
        <EmptyNote>No calls, messages or visits logged in this range.</EmptyNote>
      )}
    </ChartCard>
  );
}

// ---- how it's counted ---------------------------------------------------------

export function CountingRules() {
  return (
    <details className="rounded-lg border bg-card p-4 text-sm" data-testid="counting-rules">
      <summary className="cursor-pointer font-medium">How these numbers are counted</summary>
      <ul className="mt-2 list-disc space-y-1 pl-5 text-muted-foreground">
        <li>Dates are India time; both the first and last day are included.</li>
        <li>A win or loss counts for the lead&apos;s owner, on the day it was closed.</li>
        <li>Calls, WhatsApp, visits and check-ins count for whoever logged them, when they logged them.</li>
        <li>Win rate = won ÷ (won + lost) for leads closed in the range. Open leads aren&apos;t counted.</li>
        <li>Revenue is the deal value entered when a lead was marked Won.</li>
        <li>Heat bands: Hot 70+, Warm 40–69, Cold under 40.</li>
        <li>Reps see their own numbers; admins can look at everyone or one person.</li>
      </ul>
    </details>
  );
}

