"use client";

import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { useKanbanStore } from "@/store/kanban-store";

const MODES = [
  { id: "newest", label: "Newest", title: "Newest first" },
  { id: "fifo", label: "Oldest", title: "Oldest first" },
  { id: "hottest", label: "Hottest", title: "Highest heat score first" },
] as const;

/** Lead ordering: Newest / Oldest / Hottest. */
export function SortToggle() {
  const { sortMode, setSortMode } = useKanbanStore();

  return (
    <ToggleGroup
      type="single"
      variant="outline"
      size="sm"
      value={sortMode}
      onValueChange={(v) => v && setSortMode(v as (typeof MODES)[number]["id"])}
      aria-label="Sort leads"
    >
      {MODES.map((m) => (
        <ToggleGroupItem
          key={m.id}
          value={m.id}
          title={m.title}
          aria-label={m.title}
          className="px-3 text-xs data-[state=on]:bg-primary data-[state=on]:text-primary-foreground"
        >
          {m.label}
        </ToggleGroupItem>
      ))}
    </ToggleGroup>
  );
}
