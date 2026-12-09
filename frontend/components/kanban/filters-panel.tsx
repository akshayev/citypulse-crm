"use client";

import { useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { SlidersHorizontal, Star, Trash2, Save } from "lucide-react";
import { toast } from "sonner";
import { createClient } from "@/lib/supabase/client";
import { useKanbanStore } from "@/store/kanban-store";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";

interface SavedFilter {
  id: string;
  name: string;
  query: { heatMin?: number; tags?: string[]; search?: string };
}

function parseTags(input: string): string[] {
  return input
    .split(",")
    .map((t) => t.trim().toLowerCase())
    .filter(Boolean);
}

/** Advanced filters + saved presets (D4). */
export function FiltersPanel() {
  const queryClient = useQueryClient();
  const {
    filterHeatMin,
    filterTags,
    searchQuery,
    setFilterHeatMin,
    setFilterTags,
    applyFilters,
    resetFilters,
  } = useKanbanStore();

  const [open, setOpen] = useState(false);
  const [tagInput, setTagInput] = useState(filterTags.join(", "));
  const [saveName, setSaveName] = useState("");

  const activeCount =
    (filterHeatMin > 0 ? 1 : 0) + (filterTags.length > 0 ? 1 : 0);

  const { data: saved = [] } = useQuery<SavedFilter[]>({
    queryKey: ["saved-filters"],
    queryFn: async () => {
      const supabase = createClient();
      const { data, error } = await supabase
        .from("saved_filters")
        .select("id, name, query")
        .order("created_at", { ascending: false });
      if (error) throw error;
      return data as SavedFilter[];
    },
  });

  const saveFilter = useMutation({
    mutationFn: async (name: string) => {
      const supabase = createClient();
      // user_id defaults to auth.uid() server-side (RLS enforces it).
      const { error } = await supabase.from("saved_filters").insert({
        name,
        query: { heatMin: filterHeatMin, tags: filterTags, search: searchQuery },
      });
      if (error) throw error;
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["saved-filters"] });
      toast.success("Filter saved.");
    },
    onError: (e) =>
      toast.error(e instanceof Error ? e.message : "Could not save filter."),
  });

  const deleteFilter = useMutation({
    mutationFn: async (id: string) => {
      const supabase = createClient();
      const { error } = await supabase.from("saved_filters").delete().eq("id", id);
      if (error) throw error;
    },
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: ["saved-filters"] }),
  });

  function applyTagInput() {
    setFilterTags(parseTags(tagInput));
  }

  function recall(f: SavedFilter) {
    applyFilters({
      heatMin: f.query.heatMin ?? 0,
      tags: f.query.tags ?? [],
      search: f.query.search ?? "",
    });
    setTagInput((f.query.tags ?? []).join(", "));
    setOpen(false);
  }

  function handleReset() {
    resetFilters();
    setTagInput("");
  }

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <Button variant="outline">
          <SlidersHorizontal className="size-4" />
          Filters
          {activeCount > 0 && (
            <Badge className="ml-0.5 h-5 min-w-5 px-1.5">{activeCount}</Badge>
          )}
        </Button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-80 space-y-4">
        {/* Heat minimum */}
        <div>
          <Label className="mb-2 flex items-center gap-1.5 text-xs text-muted-foreground">
            <Star className="size-3.5 text-warning" /> Minimum heat score:{" "}
            <span className="font-semibold text-foreground">{filterHeatMin}</span>
          </Label>
          <input
            type="range"
            min={0}
            max={100}
            step={5}
            value={filterHeatMin}
            onChange={(e) => setFilterHeatMin(Number(e.target.value))}
            aria-label="Minimum heat score"
            className="w-full accent-primary"
          />
        </div>

        {/* Tags */}
        <form
          onSubmit={(e) => {
            e.preventDefault();
            applyTagInput();
          }}
          className="space-y-1.5"
        >
          <Label htmlFor="filter-tags" className="text-xs text-muted-foreground">
            Tags (comma-separated, matches any)
          </Label>
          <div className="flex gap-1.5">
            <Input
              id="filter-tags"
              value={tagInput}
              onChange={(e) => setTagInput(e.target.value)}
              onBlur={applyTagInput}
              placeholder="vip, follow-up"
              className="h-8 text-xs"
            />
            <Button type="submit" variant="secondary" size="sm">
              Apply
            </Button>
          </div>
        </form>

        {/* Save current */}
        <form
          onSubmit={(e) => {
            e.preventDefault();
            const name = saveName.trim();
            if (!name) return;
            saveFilter.mutate(name, { onSuccess: () => setSaveName("") });
          }}
          className="space-y-1.5"
        >
          <Label htmlFor="filter-name" className="text-xs text-muted-foreground">
            Save these filters as…
          </Label>
          <div className="flex gap-1.5">
            <Input
              id="filter-name"
              value={saveName}
              onChange={(e) => setSaveName(e.target.value)}
              placeholder="e.g. Hot salons"
              className="h-8 text-xs"
            />
            <Button type="submit" variant="secondary" size="sm" disabled={!saveName.trim() || saveFilter.isPending}>
              <Save className="size-3.5" /> Save
            </Button>
          </div>
        </form>

        <Button variant="ghost" size="sm" onClick={handleReset} className="h-7 px-2 text-xs text-muted-foreground">
          Reset all
        </Button>

        {/* Saved filters */}
        {saved.length > 0 && (
          <div className="border-t pt-3">
            <p className="mb-2 text-xs font-medium text-muted-foreground">Saved filters</p>
            <ul className="max-h-40 space-y-0.5 overflow-y-auto">
              {saved.map((f) => (
                <li key={f.id} className="group flex items-center justify-between gap-2 rounded-md hover:bg-accent">
                  <button
                    onClick={() => recall(f)}
                    className="flex-1 truncate px-2 py-1.5 text-left text-xs text-foreground"
                  >
                    {f.name}
                  </button>
                  <button
                    onClick={() => deleteFilter.mutate(f.id)}
                    aria-label={`Delete filter ${f.name}`}
                    className="px-2 text-muted-foreground opacity-0 transition-opacity hover:text-destructive focus-visible:opacity-100 group-hover:opacity-100"
                  >
                    <Trash2 className="size-3.5" />
                  </button>
                </li>
              ))}
            </ul>
          </div>
        )}
      </PopoverContent>
    </Popover>
  );
}
