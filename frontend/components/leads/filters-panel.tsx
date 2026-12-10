"use client";

import { useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { Save, SlidersHorizontal, Star, Trash2 } from "lucide-react";
import { toast } from "sonner";
import { createClient } from "@/lib/supabase/client";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { useTeamOptions } from "@/lib/team/data";
import { useKanbanStore, NO_FILTERS, type ViewFilters } from "@/store/kanban-store";
import type { DueFilter, OwnerFilter, SortMode } from "@/lib/leads/types";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";

/** Stored in saved_filters.query. Older saves only had heatMin / tags / search. */
type SavedQuery = Partial<ViewFilters> & { search?: string; sort?: SortMode };
interface SavedView {
  id: string;
  name: string;
  query: SavedQuery;
}

const selectClass =
  "h-8 w-full rounded-md border border-input bg-background px-2 text-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

function parseTags(input: string): string[] {
  return input
    .split(",")
    .map((t) => t.trim().toLowerCase())
    .filter(Boolean);
}

/** Cities and niches that exist, for the filter suggestions. */
function usePlaces(enabled: boolean) {
  return useQuery({
    queryKey: ["places"],
    enabled,
    staleTime: 5 * 60_000,
    queryFn: async () => {
      const { data, error } = await createClient().from("cleaned_shops").select("city, niche").limit(1000);
      if (error) throw error;
      const uniq = (v: (string | null)[]) => [...new Set(v.filter(Boolean) as string[])].sort();
      return { cities: uniq(data.map((r) => r.city)), niches: uniq(data.map((r) => r.niche)) };
    },
  });
}

export function FiltersPanel() {
  const queryClient = useQueryClient();
  const filters = useKanbanStore((s) => s.filters);
  const searchQuery = useKanbanStore((s) => s.searchQuery);
  const sortMode = useKanbanStore((s) => s.sortMode);
  const setFilters = useKanbanStore((s) => s.setFilters);
  const setSearchQuery = useKanbanStore((s) => s.setSearchQuery);
  const setSortMode = useKanbanStore((s) => s.setSortMode);
  const resetFilters = useKanbanStore((s) => s.resetFilters);

  const [open, setOpen] = useState(false);
  const { user } = useCurrentUser();
  const isAdmin = user?.role === "admin";
  const people = useTeamOptions(user?.id, isAdmin);
  const [tagInput, setTagInput] = useState(filters.tags.join(", "));
  const [saveName, setSaveName] = useState("");
  const { data: places } = usePlaces(open);

  const activeCount = [
    filters.heatMin > 0,
    filters.tags.length > 0,
    !!filters.city,
    !!filters.niche,
    !!filters.due,
    filters.owner !== "any",
  ].filter(Boolean).length;

  const { data: saved = [] } = useQuery<SavedView[]>({
    queryKey: ["saved-filters"],
    queryFn: async () => {
      const { data, error } = await createClient()
        .from("saved_filters")
        .select("id, name, query")
        .order("created_at", { ascending: false });
      if (error) throw error;
      return data as SavedView[];
    },
  });

  const saveView = useMutation({
    mutationFn: async (name: string) => {
      // user_id defaults to auth.uid() server-side (RLS enforces it).
      const { error } = await createClient()
        .from("saved_filters")
        .insert({ name, query: { ...filters, search: searchQuery, sort: sortMode } });
      if (error) throw error;
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["saved-filters"] });
      toast.success("View saved.");
    },
    onError: (e) => toast.error(e instanceof Error ? e.message : "Could not save the view."),
  });

  const deleteView = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await createClient().from("saved_filters").delete().eq("id", id);
      if (error) throw error;
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["saved-filters"] }),
  });

  function recall(v: SavedView) {
    const { search, sort, ...rest } = v.query;
    setFilters({ ...NO_FILTERS, ...rest });
    setSearchQuery(search ?? "");
    if (sort) setSortMode(sort);
    setTagInput((rest.tags ?? []).join(", "));
    setOpen(false);
  }

  function reset() {
    resetFilters();
    setTagInput("");
  }

  return (
    <Popover
      open={open}
      onOpenChange={(o) => {
        setOpen(o);
        if (o) setTagInput(filters.tags.join(", "));
      }}
    >
      <PopoverTrigger asChild>
        <Button variant="outline">
          <SlidersHorizontal className="size-4" />
          Filters
          {activeCount > 0 && <Badge className="ml-0.5 h-5 min-w-5 px-1.5">{activeCount}</Badge>}
        </Button>
      </PopoverTrigger>
      <PopoverContent align="end" className="max-h-[75vh] w-80 space-y-4 overflow-y-auto">
        <div className="grid grid-cols-2 gap-2">
          <div className="space-y-1">
            <Label htmlFor="filter-due" className="text-xs text-muted-foreground">
              Follow-up
            </Label>
            <select
              id="filter-due"
              className={selectClass}
              value={filters.due}
              onChange={(e) => setFilters({ due: e.target.value as DueFilter })}
            >
              <option value="">Any time</option>
              <option value="overdue">Overdue</option>
              <option value="today">Due today</option>
              <option value="week">Due this week</option>
              <option value="none">Not scheduled</option>
            </select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="filter-owner" className="text-xs text-muted-foreground">
              Owner
            </Label>
            <select
              id="filter-owner"
              className={selectClass}
              value={filters.owner}
              onChange={(e) => setFilters({ owner: e.target.value as OwnerFilter })}
            >
              <option value="any">Anyone</option>
              <option value="me">Mine</option>
              <option value="unassigned">Unassigned</option>
              {isAdmin &&
                people
                  .filter((t) => !t.isMe)
                  .map((t) => (
                    <option key={t.id} value={t.id}>
                      {t.label}
                      {t.active ? "" : " (deactivated)"}
                    </option>
                  ))}
            </select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="filter-city" className="text-xs text-muted-foreground">
              City
            </Label>
            <select
              id="filter-city"
              className={selectClass}
              value={filters.city}
              onChange={(e) => setFilters({ city: e.target.value })}
            >
              <option value="">All cities</option>
              {(places?.cities ?? (filters.city ? [filters.city] : [])).map((c) => (
                <option key={c} value={c}>
                  {c}
                </option>
              ))}
            </select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="filter-niche" className="text-xs text-muted-foreground">
              Niche
            </Label>
            <select
              id="filter-niche"
              className={selectClass}
              value={filters.niche}
              onChange={(e) => setFilters({ niche: e.target.value })}
            >
              <option value="">All niches</option>
              {(places?.niches ?? (filters.niche ? [filters.niche] : [])).map((n) => (
                <option key={n} value={n}>
                  {n}
                </option>
              ))}
            </select>
          </div>
        </div>

        <div>
          <Label htmlFor="filter-heat" className="mb-2 flex items-center gap-1.5 text-xs text-muted-foreground">
            <Star className="size-3.5 text-warning" /> Minimum heat score:{" "}
            <span className="font-semibold text-foreground">{filters.heatMin}</span>
          </Label>
          <input
            id="filter-heat"
            type="range"
            min={0}
            max={100}
            step={5}
            value={filters.heatMin}
            onChange={(e) => setFilters({ heatMin: Number(e.target.value) })}
            className="w-full accent-primary"
          />
        </div>

        <form
          onSubmit={(e) => {
            e.preventDefault();
            setFilters({ tags: parseTags(tagInput) });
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
              onBlur={() => setFilters({ tags: parseTags(tagInput) })}
              placeholder="vip, hot"
              className="h-8 text-xs"
            />
            <Button type="submit" variant="secondary" size="sm">
              Apply
            </Button>
          </div>
        </form>

        <Button variant="ghost" size="sm" onClick={reset} className="h-7 px-2 text-xs text-muted-foreground">
          Reset all
        </Button>

        <div className="space-y-2 border-t pt-3">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              const name = saveName.trim();
              if (name) saveView.mutate(name, { onSuccess: () => setSaveName("") });
            }}
            className="space-y-1.5"
          >
            <Label htmlFor="filter-name" className="text-xs text-muted-foreground">
              Save this view as…
            </Label>
            <div className="flex gap-1.5">
              <Input
                id="filter-name"
                value={saveName}
                onChange={(e) => setSaveName(e.target.value)}
                placeholder="e.g. Hot salons, overdue"
                maxLength={60}
                className="h-8 text-xs"
              />
              <Button type="submit" variant="secondary" size="sm" disabled={!saveName.trim() || saveView.isPending}>
                <Save className="size-3.5" /> Save
              </Button>
            </div>
          </form>
          {saved.length > 0 && (
            <ul className="max-h-40 space-y-0.5 overflow-y-auto" aria-label="Saved views">
              {saved.map((v) => (
                <li key={v.id} className="group flex items-center justify-between gap-2 rounded-md hover:bg-accent">
                  <button onClick={() => recall(v)} className="flex-1 truncate px-2 py-1.5 text-left text-xs">
                    {v.name}
                  </button>
                  <button
                    onClick={() => deleteView.mutate(v.id)}
                    aria-label={`Delete view ${v.name}`}
                    className="px-2 text-muted-foreground opacity-0 transition-opacity hover:text-destructive focus-visible:opacity-100 group-hover:opacity-100"
                  >
                    <Trash2 className="size-3.5" />
                  </button>
                </li>
              ))}
            </ul>
          )}
        </div>
      </PopoverContent>
    </Popover>
  );
}
