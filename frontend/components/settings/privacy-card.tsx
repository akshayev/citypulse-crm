"use client";

import { useState } from "react";
import Link from "next/link";
import { formatDistanceToNow } from "date-fns";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { ShieldCheck } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import { TEAM_SETTINGS_KEY, useTeamSettings } from "@/lib/analytics/data";
import { setContactCap } from "@/lib/compliance";

const field =
  "h-9 rounded-md border border-input bg-background px-2 text-sm shadow-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

/** Admin: what CityPulse keeps and for how long, and the contact warning. */
export function PrivacyCard() {
  const queryClient = useQueryClient();
  const { data: settings } = useTeamSettings();
  // Unsaved edits; empty = show the saved values.
  const [draft, setDraft] = useState<{ cap?: number; days?: number }>({});
  const [saving, setSaving] = useState(false);
  const cap = draft.cap ?? settings?.contact_cap ?? 3;
  const days = draft.days ?? settings?.contact_window_days ?? 7;
  const setCap = (v: number) => setDraft((d) => ({ ...d, cap: v }));
  const setDays = (v: number) => setDraft((d) => ({ ...d, days: v }));

  const dirty = !!settings && (cap !== settings.contact_cap || days !== settings.contact_window_days);
  const last = settings?.retention_last_run;
  const counts = settings?.retention_last_counts;

  async function save() {
    setSaving(true);
    try {
      await setContactCap(cap, days);
      await queryClient.invalidateQueries({ queryKey: TEAM_SETTINGS_KEY });
      setDraft({});
      toast.success("Contact warning saved.");
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't save.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <Card className="gap-4 p-5" data-testid="privacy-card">
      <div className="flex items-center gap-2">
        <ShieldCheck className="size-5 text-primary" />
        <h2 className="text-base font-semibold">Data &amp; privacy</h2>
      </div>

      <div className="space-y-2">
        <h3 className="text-sm font-medium">What CityPulse keeps, and for how long</h3>
        <ul className="list-disc space-y-1 pl-5 text-sm text-muted-foreground">
          <li>Raw Google Maps results: 90 days (only needed while a scrape runs).</li>
          <li>Scrape runs, automatic retries and reviewed duplicates: 180 days.</li>
          <li>
            Leads lost more than a year ago: the phone, website, address and notes are removed. The name, city, niche
            and outcome stay so analytics still add up.
          </li>
          <li>The do-not-contact list and the audit log are kept for good.</li>
          <li>Database backups are kept for 7 days.</li>
        </ul>
        <p className="text-xs text-muted-foreground" data-testid="retention-last-run">
          {last
            ? `Last clean-up ${formatDistanceToNow(new Date(last), { addSuffix: true })}: ${counts?.raw_scrapes ?? 0} raw results, ${counts?.pipeline_runs ?? 0} old runs and ${counts?.leads_blanked ?? 0} old leads cleaned.`
            : "The first clean-up runs tonight after 3 AM (India time)."}{" "}
          <Link href="/privacy" className="text-primary underline underline-offset-2">
            Privacy notice
          </Link>
          {" · "}
          <Link href="/dashboard/audit" className="text-primary underline underline-offset-2">
            Audit log
          </Link>
        </p>
      </div>

      <div className="space-y-2">
        <h3 className="text-sm font-medium">Contact warning</h3>
        <p className="text-sm text-muted-foreground">
          Reps are asked to confirm before calling or messaging a business this many times in a row. It&apos;s a warning,
          not a block.
        </p>
        <div className="flex flex-wrap items-end gap-3">
          <div className="space-y-1">
            <Label htmlFor="contact-cap">Tries</Label>
            <select id="contact-cap" className={field} value={cap} onChange={(e) => setCap(Number(e.target.value))}>
              {[1, 2, 3, 4, 5, 6, 8, 10].map((n) => (
                <option key={n} value={n}>
                  {n}
                </option>
              ))}
            </select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="contact-window">Within</Label>
            <select id="contact-window" className={field} value={days} onChange={(e) => setDays(Number(e.target.value))}>
              {[1, 3, 7, 14, 30].map((n) => (
                <option key={n} value={n}>
                  {n === 1 ? "1 day" : `${n} days`}
                </option>
              ))}
            </select>
          </div>
          <Button size="sm" onClick={save} disabled={!dirty || saving}>
            {saving && <Spinner className="text-primary-foreground" />} Save
          </Button>
        </div>
      </div>
    </Card>
  );
}
