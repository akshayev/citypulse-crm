"use client";

import * as React from "react";
import { Card } from "@/components/ui/card";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";
import { cn } from "@/lib/utils";

/**
 * Small hand-built charts for Analytics (no chart library). Rules, from the
 * dataviz guide: thin marks (bars <= 24px, 4px rounded data end, square at the
 * baseline), 2px surface gaps between touching marks, hairline solid grid,
 * text in text colours (never the series colour), a tooltip on every mark that
 * also works with the keyboard, and a table version of every chart.
 */

// ---- card ----------------------------------------------------------------

export function ChartCard({
  title,
  description,
  action,
  table,
  children,
  className,
  testId,
}: {
  title: string;
  description?: React.ReactNode;
  action?: React.ReactNode;
  /** The same numbers as a table (for screen readers, and anyone who prefers it). */
  table?: React.ReactNode;
  children: React.ReactNode;
  className?: string;
  testId?: string;
}) {
  return (
    <Card className={cn("gap-4 p-4 sm:p-5", className)} data-testid={testId}>
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0">
          <h2 className="text-sm font-semibold">{title}</h2>
          {description && <p className="mt-0.5 text-xs text-muted-foreground">{description}</p>}
        </div>
        {action}
      </div>
      {children}
      {table && (
        <details className="group text-sm">
          <summary className="w-fit cursor-pointer rounded text-xs text-muted-foreground hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring">
            <span className="group-open:hidden">Show as table</span>
            <span className="hidden group-open:inline">Hide table</span>
          </summary>
          <div className="mt-2 overflow-x-auto">{table}</div>
        </details>
      )}
    </Card>
  );
}

/** A plain data table for the "Show as table" views. */
export function DataTable({
  caption,
  head,
  rows,
}: {
  caption: string;
  head: string[];
  rows: (string | number)[][];
}) {
  return (
    <table className="w-full text-left text-xs tabular-nums">
      <caption className="sr-only">{caption}</caption>
      <thead>
        <tr className="border-b text-muted-foreground">
          {head.map((h, i) => (
            <th key={h} scope="col" className={cn("py-1.5 pr-3 font-medium", i > 0 && "text-right")}>
              {h}
            </th>
          ))}
        </tr>
      </thead>
      <tbody>
        {rows.map((r, i) => (
          <tr key={i} className="border-b last:border-0">
            {r.map((c, j) =>
              j === 0 ? (
                <th key={j} scope="row" className="py-1.5 pr-3 font-normal">
                  {c}
                </th>
              ) : (
                <td key={j} className="py-1.5 pr-3 text-right">
                  {c}
                </td>
              )
            )}
          </tr>
        ))}
      </tbody>
    </table>
  );
}

// ---- helpers ---------------------------------------------------------------

/** A round axis maximum at or above n (1, 2, 5 steps). */
export function niceMax(n: number): number {
  if (n <= 0) return 1;
  const p = 10 ** Math.floor(Math.log10(n));
  for (const m of [1, 2, 2.5, 5, 10]) if (m * p >= n) return m * p;
  return 10 * p;
}

export function Swatch({ color, className }: { color: string; className?: string }) {
  return <span aria-hidden className={cn("inline-block size-2.5 shrink-0 rounded-[3px]", className)} style={{ background: color }} />;
}

export function Legend({ items }: { items: { label: string; color: string; value?: string }[] }) {
  return (
    <ul className="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
      {items.map((it) => (
        <li key={it.label} className="flex items-center gap-1.5">
          <Swatch color={it.color} />
          <span>{it.label}</span>
          {it.value && <span className="font-medium text-foreground tabular-nums">{it.value}</span>}
        </li>
      ))}
    </ul>
  );
}

// ---- column chart (one or more stacked series over time) -----------------

export interface Column {
  key: string;
  /** Axis label (short). */
  label: string;
  /** Tooltip heading (longer). */
  title: string;
  values: number[];
}

export function ColumnChart({
  data,
  series,
  format,
  ariaLabel,
  height = 160,
}: {
  data: Column[];
  series: { label: string; color: string }[];
  format: (n: number) => string;
  ariaLabel: string;
  height?: number;
}) {
  const totals = data.map((d) => d.values.reduce((a, b) => a + b, 0));
  const max = niceMax(Math.max(0, ...totals));
  const ticks = [max, max / 2, 0];
  const labelEvery = Math.max(1, Math.ceil(data.length / 8));

  return (
    <div role="group" aria-label={ariaLabel} className="space-y-3">
      <div className="flex gap-2">
        {/* y axis */}
        <div className="relative w-10 shrink-0 text-right text-[10px] text-muted-foreground tabular-nums" style={{ height }}>
          {ticks.map((t, i) => (
            <span key={i} className="absolute right-0 -translate-y-1/2" style={{ top: `${(i / 2) * 100}%` }}>
              {format(t)}
            </span>
          ))}
        </div>
        <div className="min-w-0 flex-1">
          <div className="relative" style={{ height }}>
            {ticks.map((_, i) => (
              <div
                key={i}
                aria-hidden
                className="absolute inset-x-0 h-px"
                style={{ top: `${(i / 2) * 100}%`, background: "var(--viz-grid)" }}
              />
            ))}
            <div className="absolute inset-0 flex items-end">
              {data.map((d, i) => {
                const total = totals[i];
                return (
                  <Tooltip key={d.key}>
                    <TooltipTrigger asChild>
                      <button
                        type="button"
                        aria-label={`${d.title}: ${series.map((s, j) => `${s.label} ${format(d.values[j])}`).join(", ")}`}
                        className="group flex h-full min-w-0 flex-1 items-end justify-center rounded-sm outline-none hover:bg-muted/60 focus-visible:bg-muted/60 focus-visible:ring-2 focus-visible:ring-ring"
                      >
                        <span className="flex w-[70%] max-w-6 flex-col-reverse gap-[2px]">
                          {d.values.map((v, j) =>
                            v > 0 ? (
                              <span
                                key={j}
                                className={cn("block w-full", j === lastNonZero(d.values) && "rounded-t-[4px]")}
                                style={{
                                  height: Math.max(2, (v / max) * height - (total > v ? 2 : 0)),
                                  background: series[j].color,
                                }}
                              />
                            ) : null
                          )}
                        </span>
                      </button>
                    </TooltipTrigger>
                    <TooltipContent side="top" className="text-left">
                      <p className="mb-1 font-medium">{d.title}</p>
                      {series.map((s, j) => (
                        <p key={s.label} className="flex items-center gap-2">
                          <span aria-hidden className="inline-block h-0.5 w-3 rounded" style={{ background: s.color }} />
                          <span className="font-semibold tabular-nums">{format(d.values[j])}</span>
                          <span className="opacity-80">{s.label}</span>
                        </p>
                      ))}
                    </TooltipContent>
                  </Tooltip>
                );
              })}
            </div>
          </div>
          {/* x axis */}
          <div aria-hidden className="mt-1 flex text-[10px] text-muted-foreground">
            {data.map((d, i) => (
              <span key={d.key} className="min-w-0 flex-1 overflow-visible text-center whitespace-nowrap">
                {i % labelEvery === 0 ? d.label : ""}
              </span>
            ))}
          </div>
        </div>
      </div>
      {series.length > 1 && <Legend items={series} />}
    </div>
  );
}

function lastNonZero(values: number[]) {
  for (let i = values.length - 1; i >= 0; i--) if (values[i] > 0) return i;
  return -1;
}

// ---- horizontal bars ----------------------------------------------------

export interface BarRow {
  key: string;
  label: React.ReactNode;
  /** Plain-text label for the tooltip / aria. */
  name: string;
  value: number;
  /** What's printed at the bar's tip (one number). */
  display: string;
  /** Extra lines for the tooltip. */
  detail?: string[];
}

export function BarList({
  rows,
  max,
  color = "var(--viz-accent)",
  ariaLabel,
}: {
  rows: BarRow[];
  max?: number;
  color?: string;
  ariaLabel: string;
}) {
  const top = max ?? Math.max(0, ...rows.map((r) => r.value));
  return (
    <ul aria-label={ariaLabel} className="space-y-1">
      {rows.map((r) => {
        const pct = top > 0 ? (r.value / top) * 100 : 0;
        return (
          <li key={r.key}>
            <Tooltip>
              <TooltipTrigger asChild>
                <button
                  type="button"
                  aria-label={`${r.name}: ${r.display}${r.detail?.length ? `. ${r.detail.join(". ")}` : ""}`}
                  className="grid w-full grid-cols-[minmax(5.5rem,9rem)_1fr] items-center gap-3 rounded-md px-1 py-1 text-left outline-none hover:bg-muted/60 focus-visible:bg-muted/60 focus-visible:ring-2 focus-visible:ring-ring"
                >
                  <span className="min-w-0 truncate text-xs">{r.label}</span>
                  <span className="flex min-w-0 items-center gap-2">
                    {r.value > 0 && (
                      <span
                        className="block h-3.5 shrink-0 rounded-r-[4px]"
                        // Leaves 3.5rem for the value printed at the tip.
                        style={{ width: `calc((100% - 3.5rem) * ${pct / 100})`, minWidth: 3, background: color }}
                      />
                    )}
                    <span className="shrink-0 text-xs font-medium tabular-nums">{r.display}</span>
                  </span>
                </button>
              </TooltipTrigger>
              <TooltipContent side="top" className="text-left">
                <p className="font-medium">{r.name}</p>
                <p className="font-semibold tabular-nums">{r.display}</p>
                {r.detail?.map((d) => (
                  <p key={d} className="opacity-80">
                    {d}
                  </p>
                ))}
              </TooltipContent>
            </Tooltip>
          </li>
        );
      })}
    </ul>
  );
}

// ---- tall segmented bar (one whole, split into parts) ----------------------

export function SegmentedBar({
  parts,
  ariaLabel,
}: {
  parts: { key: string; label: string; value: number; color: string; ink: "light" | "dark" }[];
  ariaLabel: string;
}) {
  const total = parts.reduce((a, p) => a + p.value, 0);
  if (total === 0) return <p className="text-sm text-muted-foreground">No open leads.</p>;
  return (
    <div className="space-y-2">
      <div role="group" aria-label={ariaLabel} className="flex h-7 w-full gap-[2px]">
        {parts
          .filter((p) => p.value > 0)
          .map((p) => {
            const share = p.value / total;
            const pct = Math.round(share * 100);
            return (
              <Tooltip key={p.key}>
                <TooltipTrigger asChild>
                  <button
                    type="button"
                    aria-label={`${p.label}: ${p.value} (${pct}%)`}
                    className="flex h-full min-w-[6px] items-center overflow-hidden rounded-[4px] px-1.5 text-[11px] font-medium tabular-nums outline-none hover:brightness-110 focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-1"
                    style={{
                      flexGrow: p.value,
                      flexBasis: 0,
                      background: p.color,
                      color: p.ink === "light" ? "#ffffff" : "#18181b",
                    }}
                  >
                    {share >= 0.1 ? `${pct}%` : ""}
                  </button>
                </TooltipTrigger>
                <TooltipContent side="top">
                  <span className="font-semibold tabular-nums">{p.value}</span> {p.label} · {pct}%
                </TooltipContent>
              </Tooltip>
            );
          })}
      </div>
      <Legend items={parts.map((p) => ({ label: p.label, color: p.color, value: String(p.value) }))} />
    </div>
  );
}
