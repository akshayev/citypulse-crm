"use client";

import { useEffect, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Spinner } from "@/components/ui/spinner";
import { createRealtimeClient } from "@/lib/supabase/client";

/**
 * Mounted once in the dashboard layout: refreshes every lead view when someone
 * else changes a lead, and falls back to polling if the live connection drops.
 */
export function LeadsSync() {
  const queryClient = useQueryClient();
  const [down, setDown] = useState(false);

  useEffect(() => {
    const { client: supabase, dispose } = createRealtimeClient();
    let pollTimer: ReturnType<typeof setInterval> | null = null;
    let debounce: ReturnType<typeof setTimeout> | null = null;
    const refresh = () => {
      if (debounce) clearTimeout(debounce);
      debounce = setTimeout(() => queryClient.invalidateQueries({ queryKey: ["leads"] }), 300);
    };
    const stopPolling = () => {
      if (pollTimer) clearInterval(pollTimer);
      pollTimer = null;
    };

    const channel = supabase
      .channel("crm_leads_realtime")
      .on("postgres_changes", { event: "*", schema: "public", table: "crm_leads" }, refresh)
      .subscribe((status) => {
        if (status === "SUBSCRIBED") {
          setDown(false);
          stopPolling();
        } else if (status === "CHANNEL_ERROR" || status === "TIMED_OUT" || status === "CLOSED") {
          setDown(true);
          refresh();
          pollTimer ??= setInterval(refresh, 8000);
        }
      });

    return () => {
      stopPolling();
      if (debounce) clearTimeout(debounce);
      supabase.removeChannel(channel);
      dispose();
    };
  }, [queryClient]);

  if (!down) return null;
  return (
    <div className="mb-3 flex items-center gap-2 rounded-lg border border-warning/20 bg-warning/10 px-3 py-1.5 text-xs text-warning">
      <Spinner className="size-3" />
      Reconnecting… live updates paused (refreshing periodically)
    </div>
  );
}
