"use client";

export const dynamic = "force-dynamic";

import { Search, X } from "lucide-react";
import { KanbanBoard } from "@/components/kanban/kanban-board";
import { BulkToolbar } from "@/components/kanban/bulk-toolbar";
import { ExportButton } from "@/components/kanban/export-button";
import { FiltersPanel } from "@/components/kanban/filters-panel";
import { SortToggle } from "@/components/kanban/sort-toggle";
import { RunningChip } from "@/components/jobs/running-chip";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { useKanbanStore } from "@/store/kanban-store";

/** Pipeline: find, sort and move leads through the stages. */
export default function DashboardPage() {
  const { searchQuery, setSearchQuery } = useKanbanStore();

  return (
    <div className="flex h-full flex-col">
      <div className="mb-4 flex flex-wrap items-center gap-2">
        <div className="relative min-w-0 flex-1 basis-56 sm:max-w-xs">
          <Search className="pointer-events-none absolute left-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
          <Input
            id="board-search"
            type="search"
            aria-label="Search leads"
            placeholder="Search leads…  ( / )"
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
        <SortToggle />
        <FiltersPanel />
        <ExportButton />
        <div className="ml-auto">
          <RunningChip />
        </div>
      </div>

      <div className="min-h-0 flex-1">
        <KanbanBoard />
      </div>

      {/* Bulk-action toolbar (shows when leads are selected) */}
      <BulkToolbar />
    </div>
  );
}
