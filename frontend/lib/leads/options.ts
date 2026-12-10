"use client";

import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";

export interface FilterOption {
  name: string;
  n: number;
}

export interface FilterOptions {
  cities: FilterOption[];
  niches: FilterOption[];
}

/** Every city and niche that has businesses (the ones this user can see). */
export function useFilterOptions(enabled = true) {
  return useQuery<FilterOptions>({
    // Under "leads" so a finished scrape refreshes it.
    queryKey: ["leads", "filter-options"],
    enabled,
    staleTime: 5 * 60_000,
    queryFn: async () => {
      const { data, error } = await createClient().rpc("lead_filter_options");
      if (error) throw error;
      const o = (data ?? {}) as Partial<FilterOptions>;
      return { cities: o.cities ?? [], niches: o.niches ?? [] };
    },
  });
}
