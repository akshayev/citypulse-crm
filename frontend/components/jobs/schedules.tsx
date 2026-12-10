"use client";

import { useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { CalendarClock, Pencil, Plus, Trash2 } from "lucide-react";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Skeleton } from "@/components/ui/skeleton";
import { Spinner } from "@/components/ui/spinner";
import { Switch } from "@/components/ui/switch";
import { useTeamOptions } from "@/lib/team/data";
import {
  MAX_SCHEDULES,
  NICHES,
  SCHEDULES_KEY,
  TARGETS,
  WEEKDAYS,
  budgetReserve,
  capitalise,
  deleteSchedule,
  describeDays,
  formatTime,
  formatWhen,
  maxSearchesFor,
  runsPerMonth,
  saveSchedule,
  searchesPerMonth,
  setScheduleEnabled,
  useCitySuggestions,
  useSchedules,
  type Niche,
  type Schedule,
} from "@/lib/scrapes/schedules";

type Usage = { serpapi_month_used?: number; serpapi_month_limit?: number };

const field =
  "w-full rounded-md border border-input bg-background px-3 py-2 text-sm shadow-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

const LAST: Record<string, { label: string; variant: "secondary" | "destructive" | "outline" }> = {
  done: { label: "Done", variant: "secondary" },
  failed: { label: "Failed", variant: "destructive" },
  skipped: { label: "Skipped", variant: "outline" },
};

function useUsage() {
  return useQuery<Usage | null>({
    queryKey: ["api-usage"],
    queryFn: async () => {
      const res = await fetch("/api/usage");
      return res.ok ? res.json() : null;
    },
  });
}

/** Admin: scrapes that run by themselves on chosen weekdays at a set time. */
export function ScheduledScrapes({ meId }: { meId?: string }) {
  const queryClient = useQueryClient();
  const { data: schedules = [], isLoading, isError, refetch } = useSchedules();
  const { data: usage } = useUsage();
  const names = new Map(useTeamOptions(meId, true).map((o) => [o.id, o.isMe ? "you" : o.label]));
  const [editing, setEditing] = useState<Schedule | "new" | null>(null);
  const [deleting, setDeleting] = useState<Schedule | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);

  const cap = usage?.serpapi_month_limit ?? 0;
  const reserve = cap ? budgetReserve(cap) : 0;
  const monthly = schedules
    .filter((s) => s.enabled)
    .reduce((sum, s) => sum + searchesPerMonth(s.days, s.target), 0);

  const refresh = () => queryClient.invalidateQueries({ queryKey: SCHEDULES_KEY });

  async function toggle(s: Schedule, enabled: boolean) {
    setBusyId(s.id);
    try {
      await setScheduleEnabled(s.id, enabled);
      await refresh();
      toast.success(enabled ? "Schedule turned on." : "Schedule paused.");
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't change the schedule.");
    } finally {
      setBusyId(null);
    }
  }

  return (
    <Card className="gap-0 p-0" data-testid="schedules">
      <div className="flex flex-wrap items-start justify-between gap-3 border-b px-4 py-3">
        <div className="min-w-0">
          <h2 className="text-base font-semibold">Scheduled scrapes</h2>
          <p className="text-sm text-muted-foreground">
            Runs by itself on the days and time you pick (India time). New leads are shared out as usual.
          </p>
        </div>
        <Button
          size="sm"
          onClick={() => setEditing("new")}
          disabled={schedules.length >= MAX_SCHEDULES}
          title={schedules.length >= MAX_SCHEDULES ? `At most ${MAX_SCHEDULES} schedules` : undefined}
        >
          <Plus className="size-4" /> New schedule
        </Button>
      </div>

      {isLoading ? (
        <div className="space-y-3 p-4">
          {[0, 1].map((i) => (
            <Skeleton key={i} className="h-12 w-full" />
          ))}
        </div>
      ) : isError ? (
        <div className="p-8 text-center text-sm text-muted-foreground">
          <p>Couldn&apos;t load scheduled scrapes.</p>
          <Button variant="outline" size="sm" className="mt-3" onClick={() => refetch()}>
            Retry
          </Button>
        </div>
      ) : schedules.length === 0 ? (
        <div className="flex flex-col items-center gap-2 p-8 text-center text-sm text-muted-foreground">
          <CalendarClock className="size-6" aria-hidden />
          <p>No scheduled scrapes yet. Add one to bring new businesses in every week without lifting a finger.</p>
        </div>
      ) : (
        <ul className="divide-y" data-testid="schedule-list">
          {schedules.map((s) => {
            const last = s.last_status ? LAST[s.last_status] : null;
            const what = `${s.niche} in ${s.city}`;
            const by = s.created_by ? names.get(s.created_by) : undefined;
            return (
              <li
                key={s.id}
                className="flex flex-wrap items-center gap-x-4 gap-y-2 px-4 py-3"
                data-testid="schedule-row"
                data-enabled={s.enabled}
              >
                <div className="min-w-0 flex-1 basis-56">
                  <p className="truncate text-sm font-medium">{capitalise(what)}</p>
                  <p className="text-xs text-muted-foreground">
                    {describeDays(s.days)} at {formatTime(s.run_at)} · {s.target} new per run
                    {by && <> · added by {by}</>}
                  </p>
                </div>
                <div className="min-w-0 basis-44 text-xs">
                  <p className={s.enabled ? "text-foreground" : "text-muted-foreground"} data-testid="schedule-next">
                    {s.enabled ? <>Next: {formatWhen(s.next_run_at)}</> : "Paused"}
                  </p>
                  <p className="mt-0.5 flex items-center gap-1.5 text-muted-foreground">
                    Last:{" "}
                    {last ? (
                      <>
                        <Badge variant={last.variant} className="font-normal">
                          {last.label}
                        </Badge>
                        <span>{formatWhen(s.last_run_at)}</span>
                      </>
                    ) : (
                      "not run yet"
                    )}
                  </p>
                </div>
                <div className="flex items-center gap-1">
                  <Switch
                    checked={s.enabled}
                    disabled={busyId === s.id}
                    onCheckedChange={(v) => void toggle(s, v)}
                    aria-label={`${s.enabled ? "Pause" : "Turn on"} ${what}`}
                    className="mr-2"
                  />
                  <Button
                    variant="ghost"
                    size="icon"
                    className="size-9"
                    onClick={() => setEditing(s)}
                    aria-label={`Edit ${what}`}
                  >
                    <Pencil className="size-4" />
                  </Button>
                  <Button
                    variant="ghost"
                    size="icon"
                    className="size-9 text-muted-foreground hover:text-destructive"
                    onClick={() => setDeleting(s)}
                    aria-label={`Delete ${what}`}
                  >
                    <Trash2 className="size-4" />
                  </Button>
                </div>
              </li>
            );
          })}
        </ul>
      )}

      <p className="border-t px-4 py-3 text-xs text-muted-foreground" data-testid="schedule-budget-note">
        {cap ? (
          <>
            Turned-on schedules use up to {monthly} of your {cap} monthly searches. Scheduled runs are skipped once
            fewer than {reserve} are left, so manual scrapes still work.
          </>
        ) : (
          "Scheduled runs are skipped when the month's searches run low, so manual scrapes still work."
        )}
      </p>

      {editing && (
        <ScheduleDialog
          schedule={editing === "new" ? null : editing}
          usage={usage ?? null}
          onClose={() => setEditing(null)}
          onSaved={refresh}
        />
      )}
      <DeleteScheduleDialog schedule={deleting} onClose={() => setDeleting(null)} onDeleted={refresh} />
    </Card>
  );
}

function ScheduleDialog({
  schedule,
  usage,
  onClose,
  onSaved,
}: {
  schedule: Schedule | null;
  usage: Usage | null;
  onClose: () => void;
  onSaved: () => Promise<unknown>;
}) {
  const [city, setCity] = useState(schedule?.city ?? "");
  const [niche, setNiche] = useState<Niche | "">(schedule?.niche ?? "");
  const [target, setTarget] = useState<number>(schedule?.target ?? 20);
  const [days, setDays] = useState<number[]>(schedule?.days ?? [1, 3, 5]);
  const [time, setTime] = useState((schedule?.run_at ?? "09:00").slice(0, 5));
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const { data: cities = [] } = useCitySuggestions(true);

  const cap = usage?.serpapi_month_limit;
  const left = cap != null ? Math.max(0, cap - (usage?.serpapi_month_used ?? 0)) : null;
  const runs = runsPerMonth(days);
  const searches = searchesPerMonth(days, target);

  function toggleDay(n: number) {
    setDays((d) => (d.includes(n) ? d.filter((x) => x !== n) : [...d, n].sort((a, b) => a - b)));
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setError(null);
    if (!city.trim()) return setError("Enter a city.");
    if (!niche) return setError("Pick a niche.");
    if (days.length === 0) return setError("Pick at least one day.");
    if (!/^\d{2}:\d{2}$/.test(time)) return setError("Pick a time.");
    setSaving(true);
    try {
      await saveSchedule({ city: city.trim(), niche, target, days, run_at: time }, schedule?.id);
      await onSaved();
      toast.success(schedule ? "Schedule saved." : "Schedule added.");
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't save the schedule.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-h-[90dvh] max-w-md overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{schedule ? "Edit scheduled scrape" : "New scheduled scrape"}</DialogTitle>
          <DialogDescription>Each run continues where the last one stopped and brings only new businesses.</DialogDescription>
        </DialogHeader>

        <form onSubmit={submit} className="space-y-4" noValidate>
          <div className="space-y-1.5">
            <Label htmlFor="schedule-city">City</Label>
            <Input
              id="schedule-city"
              list="schedule-city-options"
              autoComplete="off"
              placeholder="e.g. Kochi"
              value={city}
              maxLength={120}
              onChange={(e) => setCity(e.target.value)}
            />
            <datalist id="schedule-city-options">
              {cities.map((c) => (
                <option key={c.city} value={c.city}>
                  {c.leads ? `${c.leads} leads` : undefined}
                </option>
              ))}
            </datalist>
          </div>

          <div className="grid gap-4 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label htmlFor="schedule-niche">Niche</Label>
              <select
                id="schedule-niche"
                className={field}
                value={niche}
                onChange={(e) => setNiche(e.target.value as Niche)}
              >
                <option value="">Select a niche…</option>
                {NICHES.map((n) => (
                  <option key={n} value={n}>
                    {capitalise(n)}
                  </option>
                ))}
              </select>
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="schedule-target">New per run</Label>
              <select
                id="schedule-target"
                className={field}
                value={target}
                onChange={(e) => setTarget(Number(e.target.value))}
              >
                {TARGETS.map((t) => (
                  <option key={t} value={t}>
                    {t} businesses
                  </option>
                ))}
              </select>
            </div>
          </div>

          <fieldset className="space-y-1.5">
            <legend className="text-sm font-medium">Days</legend>
            <div className="flex flex-wrap gap-1.5" data-testid="schedule-days">
              {WEEKDAYS.map((d) => {
                const on = days.includes(d.n);
                return (
                  <button
                    key={d.n}
                    type="button"
                    aria-pressed={on}
                    aria-label={d.long}
                    onClick={() => toggleDay(d.n)}
                    className={`h-9 min-w-11 rounded-md border px-2 text-sm font-medium transition-colors focus-visible:ring-[3px] focus-visible:ring-ring/40 focus-visible:outline-none ${
                      on
                        ? "border-primary bg-primary text-primary-foreground"
                        : "border-input bg-background text-foreground hover:bg-muted"
                    }`}
                  >
                    {d.short}
                  </button>
                );
              })}
            </div>
            <div className="flex gap-3 text-xs">
              <button type="button" className="text-primary underline-offset-2 hover:underline" onClick={() => setDays([1, 2, 3, 4, 5, 6, 7])}>
                Every day
              </button>
              <button type="button" className="text-primary underline-offset-2 hover:underline" onClick={() => setDays([1, 2, 3, 4, 5])}>
                Weekdays
              </button>
            </div>
          </fieldset>

          <div className="space-y-1.5">
            <Label htmlFor="schedule-time">Time (India time)</Label>
            <Input
              id="schedule-time"
              type="time"
              step={60}
              value={time}
              onChange={(e) => setTime(e.target.value)}
              className="w-36"
            />
          </div>

          <p className="rounded-lg border bg-muted/50 px-3 py-2 text-xs text-muted-foreground" data-testid="schedule-estimate">
            {days.length === 0
              ? "Pick at least one day."
              : `About ${runs} run${runs === 1 ? "" : "s"} a month · up to ${searches} searches (${maxSearchesFor(target)} a run)`}
            {days.length > 0 && left != null && cap != null && ` · ${left} of ${cap} left this month.`}
          </p>

          {error && (
            <p role="alert" className="rounded-lg border border-destructive/50 bg-background p-3 text-sm font-medium text-destructive">
              {error}
            </p>
          )}

          <DialogFooter>
            <Button type="button" variant="outline" onClick={onClose}>
              Cancel
            </Button>
            <Button type="submit" disabled={saving}>
              {saving && <Spinner className="text-primary-foreground" />}
              {schedule ? "Save" : "Add schedule"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

function DeleteScheduleDialog({
  schedule,
  onClose,
  onDeleted,
}: {
  schedule: Schedule | null;
  onClose: () => void;
  onDeleted: () => Promise<unknown>;
}) {
  const [busy, setBusy] = useState(false);

  async function confirm() {
    if (!schedule) return;
    setBusy(true);
    try {
      await deleteSchedule(schedule.id);
      await onDeleted();
      toast.success("Schedule deleted.");
      onClose();
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't delete the schedule.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <AlertDialog open={!!schedule} onOpenChange={(o) => !o && onClose()}>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>Delete this scheduled scrape?</AlertDialogTitle>
          <AlertDialogDescription>
            {schedule ? `${capitalise(schedule.niche)} in ${schedule.city}` : ""} will stop running. Past runs and the
            leads they found stay. To stop it for a while instead, turn it off.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel>Cancel</AlertDialogCancel>
          <AlertDialogAction
            onClick={(e) => {
              e.preventDefault();
              void confirm();
            }}
            disabled={busy}
            className="bg-destructive text-white hover:bg-destructive/90"
          >
            {busy && <Spinner />} Delete
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
