"use client";

import Link from "next/link";
import { LayoutGrid, List, Search, X } from "lucide-react";
import { RunningChip } from "@/components/jobs/running-chip";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { cn } from "@/lib/utils";
import { useKanbanStore } from "@/store/kanban-store";
import type { SortMode } from "@/lib/leads/types";
import { ExportButton } from "./export-button";
import { FiltersPanel } from "./filters-panel";

const SORTS: { id: SortMode; label: string }[] = [
  { id: "newest", label: "Newest first" },
  { id: "oldest", label: "Oldest first" },
  { id: "hottest", label: "Hottest first" },
  { id: "follow_up", label: "Follow-up soonest" },
  { id: "last_contacted", label: "Recently contacted" },
];

function ViewSwitch({ view }: { view: "list" | "board" }) {
  const item = (href: string, id: "list" | "board", Icon: typeof List, label: string) => (
    <Link
      href={href}
      aria-current={view === id ? "page" : undefined}
      className={cn(
        "inline-flex items-center gap-1.5 rounded-md px-3 py-1.5 text-sm transition-colors",
        view === id ? "bg-card font-medium shadow-sm" : "text-muted-foreground hover:text-foreground"
      )}
    >
      <Icon className="size-4" />
      {label}
    </Link>
  );
  return (
    <nav aria-label="View" className="inline-flex gap-1 rounded-lg bg-muted p-1">
      {item("/dashboard/leads", "list", List, "List")}
      {item("/dashboard/board", "board", LayoutGrid, "Board")}
    </nav>
  );
}

export function LeadsToolbar({ view }: { view: "list" | "board" }) {
  const searchQuery = useKanbanStore((s) => s.searchQuery);
  const setSearchQuery = useKanbanStore((s) => s.setSearchQuery);
  const sortMode = useKanbanStore((s) => s.sortMode);
  const setSortMode = useKanbanStore((s) => s.setSortMode);

  return (
    <div className="mb-3 flex flex-wrap items-center gap-2">
      <ViewSwitch view={view} />
      <div className="relative min-w-0 flex-1 basis-56 sm:max-w-xs">
        <Search className="pointer-events-none absolute left-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
        <Input
          id="board-search"
          type="search"
          aria-label="Search leads"
          placeholder="Name, city or phone…  ( / )"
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
      <select
        aria-label="Sort leads"
        value={sortMode}
        onChange={(e) => setSortMode(e.target.value as SortMode)}
        className="h-9 rounded-md border border-input bg-card px-2 text-sm shadow-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40"
      >
        {SORTS.map((s) => (
          <option key={s.id} value={s.id}>
            {s.label}
          </option>
        ))}
      </select>
      <FiltersPanel />
      <ExportButton />
      <div className="ml-auto">
        <RunningChip />
      </div>
    </div>
  );
}
