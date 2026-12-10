"use client";

import dynamic from "next/dynamic";
import { useCallback, useMemo, useState, useSyncExternalStore } from "react";
import { useSearchParams } from "next/navigation";
import { ListOrdered, LocateFixed, Search, X } from "lucide-react";
import { toast } from "sonner";
import { FiltersPanel } from "@/components/leads/filters-panel";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Sheet, SheetContent, SheetDescription, SheetTitle } from "@/components/ui/sheet";
import { Spinner } from "@/components/ui/spinner";
import { PlanPanel } from "@/components/visits/plan-panel";
import { useLeadFilters } from "@/lib/hooks/use-lead-filters";
import { STAGES } from "@/lib/leads/stages";
import { cn } from "@/lib/utils";
import { useMapLeads, useVisitPlan } from "@/lib/visits/data";
import type { LatLng } from "@/lib/visits/geo";
import { useKanbanStore } from "@/store/kanban-store";
import { HEAT_COLORS, STAGE_COLORS, type ColorBy } from "./colors";
import { PinCard } from "./pin-card";

// Leaflet needs the browser; load it on the client only.
const LeadMap = dynamic(() => import("./lead-map"), {
  ssr: false,
  loading: () => (
    <div className="flex size-full items-center justify-center bg-muted">
      <Spinner className="size-6" />
    </div>
  ),
});

function Legend({ colorBy }: { colorBy: ColorBy }) {
  const items =
    colorBy === "heat"
      ? HEAT_COLORS.map((c) => ({ label: c.label, color: c.color }))
      : STAGES.map((s) => ({ label: s.label, color: STAGE_COLORS[s.id] }));
  return (
    <ul className="flex flex-wrap gap-x-3 gap-y-1 text-xs text-muted-foreground" aria-label="Pin colours">
      {items.map((i) => (
        <li key={i.label} className="flex items-center gap-1.5">
          <span className="size-2.5 rounded-full" style={{ background: i.color }} aria-hidden="true" />
          {i.label}
        </li>
      ))}
      <li className="flex items-center gap-1.5">
        <span className="flex size-3.5 items-center justify-center rounded-full bg-primary text-[8px] font-bold text-white" aria-hidden="true">
          1
        </span>
        Today&apos;s visits
      </li>
    </ul>
  );
}

const NARROW = "(max-width: 1023px)";
function subscribeNarrow(cb: () => void) {
  const mq = window.matchMedia(NARROW);
  mq.addEventListener("change", cb);
  return () => mq.removeEventListener("change", cb);
}

/** Leads on a map, today's visit plan and the route. */
export function MapView() {
  const filters = useLeadFilters();
  const searchQuery = useKanbanStore((s) => s.searchQuery);
  const setSearchQuery = useKanbanStore((s) => s.setSearchQuery);
  const search = useSearchParams();
  const [colorBy, setColorBy] = useState<ColorBy>("heat");
  const [includeClosed, setIncludeClosed] = useState(false);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [me, setMe] = useState<(LatLng & { accuracy: number }) | null>(null);
  const [locating, setLocating] = useState(false);
  const [locateTick, setLocateTick] = useState(0);
  // null = not chosen yet: /dashboard/map?plan=1 (from Today) opens the plan on phones.
  const [planChoice, setPlanOpen] = useState<boolean | null>(null);
  const narrow = useSyncExternalStore(subscribeNarrow, () => window.matchMedia(NARROW).matches, () => false);
  const planOpen = planChoice ?? (search.get("plan") === "1" && narrow);

  const { data: pins = [], isLoading, isError, refetch } = useMapLeads(filters, includeClosed);
  const { data: plan } = useVisitPlan();
  const stops = useMemo(() => plan?.stops ?? [], [plan]);
  const selected = pins.find((p) => p.id === selectedId) ?? null;
  const fitKey = JSON.stringify([filters, includeClosed]);
  const onSelect = useCallback((id: string | null) => setSelectedId(id), []);

  function locate() {
    if (!("geolocation" in navigator)) {
      toast.error("This device can't share its location.");
      return;
    }
    setLocating(true);
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        setMe({ lat: pos.coords.latitude, lng: pos.coords.longitude, accuracy: pos.coords.accuracy });
        setLocateTick((t) => t + 1);
        setLocating(false);
      },
      (err) => {
        setLocating(false);
        toast.error(
          err.code === 1
            ? "Location is turned off for CityPulse. Allow it in your phone or browser settings."
            : "Couldn't find your location. Try again outdoors."
        );
      },
      { enableHighAccuracy: true, timeout: 15000, maximumAge: 30000 }
    );
  }

  const planButtonLabel = stops.length ? `Visits (${stops.length})` : "Visits";

  return (
    <div className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center gap-2">
        <div className="relative min-w-0 flex-1 basis-48 sm:max-w-xs">
          <Search className="pointer-events-none absolute left-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
          <Input
            id="board-search"
            type="search"
            aria-label="Search leads"
            placeholder="Name, city or phone…"
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
            className="bg-card pl-8 pr-8 [&::-webkit-search-cancel-button]:hidden"
          />
          {searchQuery && (
            <Button
              variant="ghost"
              size="icon"
              className="absolute right-0.5 top-1/2 size-7 -translate-y-1/2"
              onClick={() => setSearchQuery("")}
              aria-label="Clear search"
            >
              <X className="size-3.5" />
            </Button>
          )}
        </div>
        <FiltersPanel />
        <div role="group" aria-label="Colour pins by" className="inline-flex gap-1 rounded-lg bg-muted p-1">
          {(["heat", "stage"] as const).map((c) => (
            <button
              key={c}
              type="button"
              aria-pressed={colorBy === c}
              onClick={() => setColorBy(c)}
              className={cn(
                "rounded-md px-2.5 py-1 text-sm capitalize transition-colors",
                colorBy === c ? "bg-card font-medium shadow-sm" : "text-muted-foreground hover:text-foreground"
              )}
            >
              {c}
            </button>
          ))}
        </div>
        <Button
          variant="outline"
          size="sm"
          aria-pressed={includeClosed}
          onClick={() => setIncludeClosed((v) => !v)}
          className={cn(includeClosed && "bg-accent")}
        >
          Show won &amp; lost
        </Button>
        <Button variant="outline" size="sm" onClick={locate} disabled={locating}>
          {locating ? <Spinner className="size-3.5" /> : <LocateFixed className="size-3.5" />}
          Near me
        </Button>
        <Button size="sm" className="lg:hidden" onClick={() => setPlanOpen(true)} data-testid="open-plan">
          <ListOrdered className="size-3.5" /> {planButtonLabel}
        </Button>
      </div>

      <div className="flex gap-4">
        <div className="relative isolate h-[calc(100dvh-17rem-env(safe-area-inset-top)-env(safe-area-inset-bottom))] min-h-80 min-w-0 flex-1 overflow-hidden rounded-xl border md:h-[calc(100dvh-11rem)]">
          <div className="size-full" role="region" aria-label="Map of leads">
            <LeadMap
              pins={pins}
              stops={stops}
              colorBy={colorBy}
              selectedId={selectedId}
              onSelect={onSelect}
              me={me}
              fitKey={fitKey}
              locateTick={locateTick}
            />
          </div>
          <div className="pointer-events-none absolute inset-x-0 top-0 z-[500] flex justify-center p-2">
            <span
              className="pointer-events-auto rounded-full border bg-card/95 px-3 py-1 text-xs text-muted-foreground shadow-sm"
              data-testid="pin-count"
              aria-live="polite"
            >
              {isLoading ? "Loading…" : isError ? "Couldn't load leads" : `${pins.length} ${pins.length === 1 ? "lead" : "leads"}`}
              {isError && (
                <button type="button" className="ml-2 font-medium text-foreground underline" onClick={() => void refetch()}>
                  Retry
                </button>
              )}
            </span>
          </div>
          {selected && (
            <div className="absolute inset-x-2 bottom-2 z-[500] sm:left-auto sm:right-3 sm:bottom-3 sm:w-96">
              <PinCard pin={selected} me={me} onClose={() => setSelectedId(null)} />
            </div>
          )}
        </div>
        <aside className="hidden h-[calc(100dvh-11rem)] w-80 shrink-0 overflow-hidden rounded-xl border bg-card lg:flex">
          <PlanPanel me={me} selectedId={selectedId} onSelect={setSelectedId} className="w-full" />
        </aside>
      </div>
      <Legend colorBy={colorBy} />

      <Sheet open={planOpen} onOpenChange={setPlanOpen}>
        <SheetContent side="bottom" className="max-h-[85dvh] rounded-t-2xl p-0 pb-[env(safe-area-inset-bottom)] lg:hidden">
          <SheetTitle className="sr-only">Today&apos;s visits</SheetTitle>
          <SheetDescription className="sr-only">Your stops for today, in order</SheetDescription>
          <PlanPanel
            me={me}
            selectedId={selectedId}
            onSelect={(id) => {
              setSelectedId(id);
              setPlanOpen(false);
            }}
            className="max-h-[85dvh]"
          />
        </SheetContent>
      </Sheet>
    </div>
  );
}
