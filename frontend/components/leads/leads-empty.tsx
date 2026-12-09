"use client";

import { Flame, Plus, SearchX } from "lucide-react";
import { Button } from "@/components/ui/button";
import { useRole } from "@/lib/hooks/use-role";
import { useKanbanStore } from "@/store/kanban-store";

/** No leads at all (first run) vs. nothing matching the current view. */
export function LeadsEmpty({ filtered }: { filtered: boolean }) {
  const { isAdmin } = useRole();
  const openScrapeModal = useKanbanStore((s) => s.openScrapeModal);
  const resetFilters = useKanbanStore((s) => s.resetFilters);

  if (filtered) {
    return (
      <div className="flex flex-col items-center rounded-xl border border-dashed px-6 py-14 text-center">
        <SearchX className="mb-3 size-8 text-muted-foreground" />
        <p className="text-sm font-medium">No leads match this view</p>
        <p className="mt-1 text-xs text-muted-foreground">Try a different search or clear the filters.</p>
        <Button variant="outline" size="sm" className="mt-4" onClick={resetFilters}>
          Clear search and filters
        </Button>
      </div>
    );
  }

  return (
    <div className="flex animate-fade-in flex-col items-center px-6 py-14 text-center">
      <div className="mb-5 flex size-14 items-center justify-center rounded-2xl bg-primary/10">
        <Flame className="size-7 text-primary" />
      </div>
      <h2 className="text-lg font-semibold">{isAdmin ? "Let's find some leads" : "No leads yet"}</h2>
      <p className="mt-2 max-w-md text-sm text-muted-foreground">
        {isAdmin
          ? "Run a scrape for a city and niche. CityPulse finds local businesses and scores each one so you know who to call first."
          : "Your admin runs the scrapes. New leads appear here automatically as soon as they are scored."}
      </p>
      {isAdmin && (
        <Button onClick={openScrapeModal} className="mt-6">
          <Plus className="size-4" />
          Run your first scrape
        </Button>
      )}
    </div>
  );
}
