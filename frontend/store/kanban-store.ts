import { create } from "zustand";
import type { Lead, LeadFilters, SortMode } from "@/lib/leads/types";

/**
 * App-wide UI state shared by the Leads list, the Board and the dialogs.
 */

export type ViewFilters = Omit<LeadFilters, "q">;

export const NO_FILTERS: ViewFilters = {
  statuses: [],
  heatMin: 0,
  tags: [],
  city: "",
  niche: "",
  due: "",
  owner: "any",
};

interface KanbanStore {
  scrapeModalOpen: boolean;
  openScrapeModal: () => void;
  closeScrapeModal: () => void;

  // Live progress overlay for a just-launched scrape
  activeRunId: string | null;
  setActiveRunId: (id: string | null) => void;

  // Drag state
  activeDragId: string | null;
  setActiveDragId: (id: string | null) => void;
  /** Cards shown in their new column while the update is still being saved. */
  pendingMoves: Record<string, Lead>;
  setPendingMove: (lead: Lead) => void;
  clearPendingMove: (id: string) => void;

  // Multi-select (bulk actions)
  selectedIds: string[];
  toggleSelect: (id: string) => void;
  setSelected: (ids: string[]) => void;
  clearSelection: () => void;

  // Search, filters and ordering (shared by List and Board)
  searchQuery: string;
  setSearchQuery: (query: string) => void;
  sortMode: SortMode;
  setSortMode: (mode: SortMode) => void;
  filters: ViewFilters;
  setFilters: (patch: Partial<ViewFilters>) => void;
  resetFilters: () => void;
}

export const useKanbanStore = create<KanbanStore>((set) => ({
  scrapeModalOpen: false,
  openScrapeModal: () => set({ scrapeModalOpen: true }),
  closeScrapeModal: () => set({ scrapeModalOpen: false }),

  activeRunId: null,
  setActiveRunId: (id) => set({ activeRunId: id }),

  activeDragId: null,
  setActiveDragId: (id) => set({ activeDragId: id }),
  pendingMoves: {},
  setPendingMove: (lead) => set((s) => ({ pendingMoves: { ...s.pendingMoves, [lead.id]: lead } })),
  clearPendingMove: (id) =>
    set((s) => {
      const next = { ...s.pendingMoves };
      delete next[id];
      return { pendingMoves: next };
    }),

  selectedIds: [],
  toggleSelect: (id) =>
    set((s) => ({
      selectedIds: s.selectedIds.includes(id)
        ? s.selectedIds.filter((x) => x !== id)
        : [...s.selectedIds, id],
    })),
  setSelected: (ids) => set({ selectedIds: ids }),
  clearSelection: () => set({ selectedIds: [] }),

  searchQuery: "",
  setSearchQuery: (query) => set({ searchQuery: query }),
  // Newest first by default (new scrapes must be visible)
  sortMode: "newest",
  setSortMode: (mode) => set({ sortMode: mode }),
  filters: NO_FILTERS,
  setFilters: (patch) => set((s) => ({ filters: { ...s.filters, ...patch } })),
  resetFilters: () => set({ filters: NO_FILTERS, searchQuery: "" }),
}));
