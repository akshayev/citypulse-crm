/**
 * Analytics date ranges. Every date is an India-time calendar day written as
 * "YYYY-MM-DD"; both ends are included (the database uses the same rule).
 * The maths runs on UTC midnights so the browser's own time zone never matters.
 */

export type Preset = "week" | "month" | "last_month" | "90d" | "year" | "custom";

export const PRESETS: { id: Exclude<Preset, "custom">; label: string }[] = [
  { id: "week", label: "This week" },
  { id: "month", label: "This month" },
  { id: "last_month", label: "Last month" },
  { id: "90d", label: "Last 90 days" },
  { id: "year", label: "This year" },
];

export const DEFAULT_PRESET: Exclude<Preset, "custom"> = "month";
export const MAX_RANGE_DAYS = 400;

export interface DateRange {
  from: string;
  to: string;
}

const DAY = 86_400_000;
const ISO = /^\d{4}-\d{2}-\d{2}$/;

function toUtc(d: string): number {
  const [y, m, day] = d.split("-").map(Number);
  return Date.UTC(y, m - 1, day);
}

function fromUtc(t: number): string {
  return new Date(t).toISOString().slice(0, 10);
}

export function isIsoDate(d: string | null | undefined): d is string {
  if (!d || !ISO.test(d)) return false;
  return fromUtc(toUtc(d)) === d; // rejects 2026-02-30
}

/** Today in India, as YYYY-MM-DD. */
export function istToday(now: Date = new Date()): string {
  return fromUtc(now.getTime() + 330 * 60_000);
}

export function addDays(d: string, n: number): string {
  return fromUtc(toUtc(d) + n * DAY);
}

/** Days in the range, both ends included. */
export function rangeDays(r: DateRange): number {
  return Math.round((toUtc(r.to) - toUtc(r.from)) / DAY) + 1;
}

export function presetRange(p: Exclude<Preset, "custom">, today: string = istToday()): DateRange {
  const t = new Date(toUtc(today));
  const y = t.getUTCFullYear();
  const m = t.getUTCMonth();
  switch (p) {
    case "week": {
      const sinceMonday = (t.getUTCDay() + 6) % 7;
      return { from: addDays(today, -sinceMonday), to: today };
    }
    case "month":
      return { from: fromUtc(Date.UTC(y, m, 1)), to: today };
    case "last_month":
      return { from: fromUtc(Date.UTC(y, m - 1, 1)), to: fromUtc(Date.UTC(y, m, 0)) };
    case "90d":
      return { from: addDays(today, -89), to: today };
    case "year":
      return { from: fromUtc(Date.UTC(y, 0, 1)), to: today };
  }
}

/** Which preset (if any) a range is. */
export function presetOf(r: DateRange, today: string = istToday()): Preset {
  for (const p of PRESETS) {
    const pr = presetRange(p.id, today);
    if (pr.from === r.from && pr.to === r.to) return p.id;
  }
  return "custom";
}

/** The period of the same length just before (what the deltas compare with). */
export function previousRange(r: DateRange): DateRange {
  const n = rangeDays(r);
  return { from: addDays(r.from, -n), to: addDays(r.from, -1) };
}

/** null when the range is usable, otherwise what's wrong in plain words. */
export function rangeProblem(r: DateRange): string | null {
  if (!isIsoDate(r.from) || !isIsoDate(r.to)) return "Pick both dates.";
  if (r.from > r.to) return "The start date is after the end date.";
  if (rangeDays(r) > MAX_RANGE_DAYS) return `Pick a range of ${MAX_RANGE_DAYS} days or less.`;
  return null;
}

/** Read ?from=&to= from the URL; anything unusable falls back to This month. */
export function rangeFromParams(
  from: string | null,
  to: string | null,
  today: string = istToday()
): DateRange {
  const r = { from: from ?? "", to: to ?? "" };
  return rangeProblem(r) ? presetRange(DEFAULT_PRESET, today) : r;
}

const fmtDay = new Intl.DateTimeFormat("en-IN", { day: "numeric", month: "short", timeZone: "UTC" });
const fmtDayYear = new Intl.DateTimeFormat("en-IN", {
  day: "numeric",
  month: "short",
  year: "numeric",
  timeZone: "UTC",
});

/** "3 Dec" (or "3 Dec 2025" when not this year). */
export function formatDay(d: string, today: string = istToday()): string {
  const date = new Date(toUtc(d));
  return d.slice(0, 4) === today.slice(0, 4) ? fmtDay.format(date) : fmtDayYear.format(date);
}

/** "1 – 15 Dec", for headings and the comparison note. */
export function formatRange(r: DateRange, today: string = istToday()): string {
  if (r.from === r.to) return formatDay(r.from, today);
  return `${formatDay(r.from, today)} – ${formatDay(r.to, today)}`;
}
