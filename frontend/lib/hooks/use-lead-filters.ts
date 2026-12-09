"use client";

import { useEffect, useMemo, useState } from "react";
import { useKanbanStore } from "@/store/kanban-store";
import type { LeadFilters } from "@/lib/leads/types";

/** The current view's filters, with the typed search debounced. */
export function useLeadFilters(): LeadFilters {
  const search = useKanbanStore((s) => s.searchQuery);
  const filters = useKanbanStore((s) => s.filters);
  const [q, setQ] = useState(search);
  useEffect(() => {
    const t = setTimeout(() => setQ(search), 250);
    return () => clearTimeout(t);
  }, [search]);
  return useMemo(() => ({ q: q.trim(), ...filters }), [q, filters]);
}
