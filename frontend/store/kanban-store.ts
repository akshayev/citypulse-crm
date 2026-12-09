import { create } from "zustand";

/**
 * CityPulse CRM — Zustand Store
 * Source: 05-Frontend-Architecture.md
 *
 * Manages instantaneous drag-and-drop state, sidebar toggles,
 * and modal visibility without prop-drilling.
 */

interface KanbanStore {
  // Sidebar
  sidebarOpen: boolean;
  toggleSidebar: () => void;
  setSidebarOpen: (open: boolean) => void;

  // Modals
  pitchModalOpen: boolean;
  pitchLeadId: string | null;
  openPitchModal: (leadId: string) => void;
  closePitchModal: () => void;

  scrapeModalOpen: boolean;
  openScrapeModal: () => void;
  closeScrapeModal: () => void;

  // Live progress overlay for a just-launched scrape
  activeRunId: string | null;
  setActiveRunId: (id: string | null) => void;

  leadDetailId: string | null;
  openLeadDetail: (leadId: string) => void;
  closeLeadDetail: () => void;

  // Drag state
  activeDragId: string | null;
  setActiveDragId: (id: string | null) => void;

  // Multi-select (bulk actions)
  selectedIds: string[];
  toggleSelect: (id: string) => void;
  clearSelection: () => void;

  // Search & filters (mirrored from URL for quick access)
  searchQuery: string;
  setSearchQuery: (query: string) => void;

  // Lead ordering
  sortMode: "fifo" | "newest" | "hottest";
  setSortMode: (mode: "fifo" | "newest" | "hottest") => void;

  // Advanced filters (D4)
  filterHeatMin: number; // 0 = no minimum
  filterTags: string[]; // empty = all; match leads having ANY of these
  setFilterHeatMin: (n: number) => void;
  setFilterTags: (tags: string[]) => void;
  applyFilters: (f: { heatMin?: number; tags?: string[]; search?: string }) => void;
  resetFilters: () => void;
}

export const useKanbanStore = create<KanbanStore>((set) => ({
  // Sidebar
  sidebarOpen: true,
  toggleSidebar: () => set((s) => ({ sidebarOpen: !s.sidebarOpen })),
  setSidebarOpen: (open) => set({ sidebarOpen: open }),

  // Pitch Modal
  pitchModalOpen: false,
  pitchLeadId: null,
  openPitchModal: (leadId) => set({ pitchModalOpen: true, pitchLeadId: leadId }),
  closePitchModal: () => set({ pitchModalOpen: false, pitchLeadId: null }),

  // Scrape Modal
  scrapeModalOpen: false,
  openScrapeModal: () => set({ scrapeModalOpen: true }),
  closeScrapeModal: () => set({ scrapeModalOpen: false }),

  // Scrape progress overlay
  activeRunId: null,
  setActiveRunId: (id) => set({ activeRunId: id }),

  // Lead Detail
  leadDetailId: null,
  openLeadDetail: (leadId) => set({ leadDetailId: leadId }),
  closeLeadDetail: () => set({ leadDetailId: null }),

  // Drag
  activeDragId: null,
  setActiveDragId: (id) => set({ activeDragId: id }),

  // Multi-select
  selectedIds: [],
  toggleSelect: (id) =>
    set((s) => ({
      selectedIds: s.selectedIds.includes(id)
        ? s.selectedIds.filter((x) => x !== id)
        : [...s.selectedIds, id],
    })),
  clearSelection: () => set({ selectedIds: [] }),

  // Search
  searchQuery: "",
  setSearchQuery: (query) => set({ searchQuery: query }),

  // Ordering — Newest first by default (new scrapes must be visible)
  sortMode: "newest",
  setSortMode: (mode) => set({ sortMode: mode }),

  // Advanced filters
  filterHeatMin: 0,
  filterTags: [],
  setFilterHeatMin: (n) => set({ filterHeatMin: n }),
  setFilterTags: (tags) => set({ filterTags: tags }),
  applyFilters: (f) =>
    set((s) => ({
      filterHeatMin: f.heatMin ?? s.filterHeatMin,
      filterTags: f.tags ?? s.filterTags,
      searchQuery: f.search ?? s.searchQuery,
    })),
  resetFilters: () => set({ filterHeatMin: 0, filterTags: [], searchQuery: "" }),
}));
