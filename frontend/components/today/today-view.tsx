"use client";

import { useEffect, useState } from "react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { format } from "date-fns";
import { CheckCircle2, Play } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { TODAY_BUCKETS, useTodayQueue, type TodayItem, type TodayScope } from "@/lib/leads/data";
import { cn } from "@/lib/utils";
import { useKanbanStore } from "@/store/kanban-store";
import { InstallPrompt, useInstallPromptVisible } from "@/components/shell/install-app";
import { PushPrompt } from "./push-prompt";
import { VisitsTodayCard } from "@/components/visits/visits-today-card";
import { TodayRow } from "./today-row";
import { TodaySession } from "./today-session";

function greeting(hour: number) {
  return hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening";
}

export function TodayView() {
  const router = useRouter();
  const search = useSearchParams();
  const { user } = useCurrentUser();
  const setSortMode = useKanbanStore((s) => s.setSortMode);
  const [scope, setScope] = useState<TodayScope>("mine");
  const [session, setSession] = useState<TodayItem[] | null>(null);
  const { data: items, isLoading, isError, refetch } = useTodayQueue(scope);
  const autoStart = search.get("start") === "1";
  const now = new Date();

  // The morning notification links here with ?start=1.
  if (autoStart && items?.length && !session) setSession(items);
  useEffect(() => {
    if (autoStart && items) router.replace("/dashboard");
  }, [autoStart, items, router]);

  // j / k move between rows, s starts the session.
  useEffect(() => {
    if (session) return;
    function onKey(e: KeyboardEvent) {
      const target = e.target as HTMLElement;
      if (e.metaKey || e.ctrlKey || e.altKey || target.closest("input, textarea, select, [role=dialog], [role=menu]")) return;
      if (e.key === "s" && items?.length) {
        e.preventDefault();
        setSession(items);
        return;
      }
      if (e.key !== "j" && e.key !== "k") return;
      const links = Array.from(document.querySelectorAll<HTMLElement>("[data-today-link]"));
      if (!links.length) return;
      e.preventDefault();
      const at = links.indexOf(document.activeElement as HTMLElement);
      const next = e.key === "j" ? Math.min(links.length - 1, at + 1) : Math.max(0, at - 1);
      links[next].focus();
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [items, session]);

  const installPrompt = useInstallPromptVisible();
  const sections = TODAY_BUCKETS.map((b) => ({
    ...b,
    leads: (items ?? []).filter((i) => i.bucket === b.id).map((i) => i.lead),
  })).filter((s) => s.leads.length > 0);
  const firstName = user?.name?.split(" ")[0];

  return (
    <div className="mx-auto max-w-3xl animate-fade-in space-y-4">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <h2 className="text-xl font-semibold">
            {greeting(now.getHours())}
            {firstName ? `, ${firstName}` : ""}
          </h2>
          <p className="text-sm text-muted-foreground" data-testid="today-summary">
            {format(now, "EEEE, d MMMM")}
            {sections.length > 0 && ` · ${sections.map((s) => `${s.leads.length} ${s.short}`).join(" · ")}`}
          </p>
        </div>
        <div className="flex items-center gap-2">
          {user?.role === "admin" && (
            <div role="group" aria-label="Whose leads" className="inline-flex gap-1 rounded-lg bg-muted p-1">
              {(["mine", "team"] as const).map((s) => (
                <button
                  key={s}
                  type="button"
                  aria-pressed={scope === s}
                  onClick={() => setScope(s)}
                  className={cn(
                    "rounded-md px-3 py-1 text-sm capitalize transition-colors",
                    scope === s ? "bg-card font-medium shadow-sm" : "text-muted-foreground hover:text-foreground"
                  )}
                >
                  {s}
                </button>
              ))}
            </div>
          )}
          <Button onClick={() => setSession(items ?? [])} disabled={!items?.length}>
            <Play className="size-4" /> Start
          </Button>
        </div>
      </div>

      {installPrompt.visible ? <InstallPrompt onDismiss={installPrompt.dismiss} /> : <PushPrompt />}
      <VisitsTodayCard />

      {isLoading ? (
        <div className="space-y-3" aria-label="Loading today's leads">
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-24 w-full" />
        </div>
      ) : isError ? (
        <div className="py-14 text-center">
          <p className="text-sm font-medium">Couldn&apos;t load today&apos;s leads</p>
          <Button className="mt-3" onClick={() => refetch()}>
            Retry
          </Button>
        </div>
      ) : sections.length === 0 ? (
        <Card className="items-center gap-2 p-10 text-center" data-testid="today-empty">
          <CheckCircle2 className="size-8 text-success" />
          <p className="text-sm font-medium">You&apos;re all caught up</p>
          <p className="text-xs text-muted-foreground">No follow-ups due and no new hot leads.</p>
          <Button asChild variant="outline" size="sm" onClick={() => setSortMode("hottest")}>
            <Link href="/dashboard/leads">Browse the hottest leads</Link>
          </Button>
        </Card>
      ) : (
        sections.map((s) => (
          <section key={s.id} aria-labelledby={`today-${s.id}`} data-testid={`bucket-${s.id}`}>
            <h3
              id={`today-${s.id}`}
              className={cn("mb-1.5 text-sm font-semibold", s.id === "overdue" && "text-destructive")}
            >
              {s.title} <span className="font-normal text-muted-foreground">{s.leads.length}</span>
            </h3>
            <ul className="divide-y overflow-hidden rounded-xl border bg-card">
              {s.leads.map((lead) => (
                <TodayRow key={lead.id} lead={lead} />
              ))}
            </ul>
          </section>
        ))
      )}

      {session && <TodaySession items={session} onClose={() => setSession(null)} />}
    </div>
  );
}
