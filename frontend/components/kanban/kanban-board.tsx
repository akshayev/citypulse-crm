"use client";

import { Spinner } from "@/components/ui/spinner";
import { useEffect, useCallback, useState } from "react";
import {
  DndContext,
  DragOverlay,
  closestCorners,
  KeyboardSensor,
  MouseSensor,
  TouchSensor,
  useSensor,
  useSensors,
  type DragStartEvent,
  type DragEndEvent,
} from "@dnd-kit/core";
import { sortableKeyboardCoordinates } from "@dnd-kit/sortable";
import { useQuery, keepPreviousData, useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Flame, Plus } from "lucide-react";
import { useRole } from "@/lib/hooks/use-role";
import { createClient, createRealtimeClient } from "@/lib/supabase/client";
import { useKanbanStore } from "@/store/kanban-store";
import { KanbanColumn } from "./kanban-column";
import { KanbanCard } from "./kanban-card";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";

/**
 * Lead type from crm_leads + cleaned_shops join
 */
export interface Lead {
  id: string;
  place_id: string;
  heat_score: number;
  reasoning: string | null;
  status: "new" | "contacting" | "won" | "lost";
  assigned_to: string | null;
  pitch_script: string | null;
  column_order: number;
  tags: string[] | null;
  created_at: string;
  updated_at: string;
  cleaned_shops: {
    shop_name: string;
    phone: string | null;
    website: string | null;
    address: string | null;
    city: string | null;
    rating: number | null;
    review_count: number;
    niche?: string | null;
    thumbnail_url?: string | null;
    serpapi_thumbnail?: string | null;
    data_cid?: string | null;
  } | null;
}

const COLUMNS = [
  { id: "new", title: "New", tint: "var(--stage-new)", dot: "bg-blue-500" },
  { id: "contacting", title: "Contacting", tint: "var(--stage-contacting)", dot: "bg-amber-500" },
  { id: "won", title: "Won", tint: "var(--stage-won)", dot: "bg-emerald-500" },
  { id: "lost", title: "Lost", tint: "var(--stage-lost)", dot: "bg-zinc-400" },
] as const;

/**
 * Interactive Kanban Board
 * Source: 06-UI-UX-Guidelines.md
 *
 * - @dnd-kit/core with touch sensors for mobile
 * - Optimistic UI updates via React Query
 * - Supabase Realtime WebSocket sync
 */
export function KanbanBoard() {
  const queryClient = useQueryClient();
  const {
    activeDragId,
    setActiveDragId,
    searchQuery,
    openScrapeModal,
    filterHeatMin,
    filterTags,
    sortMode,
  } = useKanbanStore();

  // Configure sensors with touch support (spec: 06)
  const sensors = useSensors(
    // Mouse only: a PointerSensor also fires for touch and turned scroll swipes into drags.
    useSensor(MouseSensor, { activationConstraint: { distance: 5 } }),
    // Tablets: drag needs a deliberate long-press, so normal scrolling never moves a card.
    useSensor(TouchSensor, { activationConstraint: { delay: 350, tolerance: 8 } }),
    // Space starts/ends a keyboard drag; Enter is left free to open the lead.
    useSensor(KeyboardSensor, {
      coordinateGetter: sortableKeyboardCoordinates,
      keyboardCodes: { start: ["Space"], cancel: ["Escape"], end: ["Space"] },
    })
  );

  // Pagination state
  const [limit, setLimit] = useState(50);
  // Phones show one stage at a time.
  const [mobileStage, setMobileStage] = useState<(typeof COLUMNS)[number]["id"]>("new");
  const { isAdmin } = useRole();

  // Fetch all leads (paginated globally), ordered per the chosen sort mode.
  const {
    data: leads = [],
    isLoading,
    isError,
    refetch,
  } = useQuery<Lead[]>({
    queryKey: ["leads", limit, sortMode],
    placeholderData: keepPreviousData, // no full-board spinner on sort / load-more
    queryFn: async () => {
      const supabase = createClient();
      let query = supabase.from("crm_leads").select(`
          *,
          cleaned_shops (
            shop_name, phone, website, address, city, rating, review_count,
            niche, thumbnail_url, serpapi_thumbnail, data_cid
          )
        `);

      // Oldest = oldest first; Newest = newest first; Hottest = highest score first.
      if (sortMode === "hottest") {
        query = query
          .order("heat_score", { ascending: false })
          .order("created_at", { ascending: true });
      } else {
        query = query.order("created_at", {
          ascending: sortMode === "fifo",
        });
      }

      const { data, error } = await query.limit(limit);
      if (error) throw error;
      return data as Lead[];
    },
  });

  // Mutation for moving cards (Optimistic UI per spec 06)
  const moveLead = useMutation({
    mutationFn: async ({
      leadId,
      newStatus,
      currentAssignedTo,
    }: {
      leadId: string;
      newStatus: string;
      currentAssignedTo: string | null;
    }) => {
      const supabase = createClient();
      const updates: { status: string; assigned_to?: string } = {
        status: newStatus,
      };

      // Claim-on-move: an unassigned lead must be assigned to the current user,
      // otherwise the RLS WITH CHECK (assigned_to = auth.uid()) rejects the
      // update for sales reps and the card silently snaps back.
      if (!currentAssignedTo) {
        const {
          data: { user },
        } = await supabase.auth.getUser();
        if (user) updates.assigned_to = user.id;
      }

      const { error } = await supabase
        .from("crm_leads")
        .update(updates)
        .eq("id", leadId);

      if (error) throw error;
    },
    // Optimistic UI: snap card instantly, rollback on error
    onMutate: async ({ leadId, newStatus }) => {
      await queryClient.cancelQueries({ queryKey: ["leads"] });
      const key = ["leads", limit, sortMode];
      const previous = queryClient.getQueryData<Lead[]>(key);

      queryClient.setQueryData<Lead[]>(key, (old) =>
        old?.map((lead) =>
          lead.id === leadId
            ? { ...lead, status: newStatus as Lead["status"] }
            : lead
        )
      );

      return { previous };
    },
    onError: (_err, _vars, context) => {
      toast.error("Failed to move lead.");
      if (context?.previous) {
        queryClient.setQueryData(["leads", limit, sortMode], context.previous);
      }
    },
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: ["leads"] });
    },
  });

  // Supabase Realtime subscription (spec: 05) with disconnect → polling fallback
  const [realtimeDown, setRealtimeDown] = useState(false);
  useEffect(() => {
    const { client: supabase, dispose } = createRealtimeClient();
    let pollTimer: ReturnType<typeof setInterval> | null = null;
    const startPolling = () => {
      if (pollTimer) return;
      pollTimer = setInterval(
        () => queryClient.invalidateQueries({ queryKey: ["leads"] }),
        8000
      );
    };
    const stopPolling = () => {
      if (pollTimer) {
        clearInterval(pollTimer);
        pollTimer = null;
      }
    };

    const channel = supabase
      .channel("crm_leads_realtime")
      .on(
        "postgres_changes",
        { event: "*", schema: "public", table: "crm_leads" },
        () => {
          // Invalidate and refetch on any remote change
          queryClient.invalidateQueries({ queryKey: ["leads"] });
        }
      )
      .subscribe((status) => {
        if (status === "SUBSCRIBED") {
          setRealtimeDown(false);
          stopPolling();
        } else if (
          status === "CHANNEL_ERROR" ||
          status === "TIMED_OUT" ||
          status === "CLOSED"
        ) {
          // Lost the live connection — degrade gracefully to polling so the
          // board still updates, and tell the user.
          setRealtimeDown(true);
          queryClient.invalidateQueries({ queryKey: ["leads"] });
          startPolling();
        }
      });

    return () => {
      stopPolling();
      supabase.removeChannel(channel);
      dispose();
    };
  }, [queryClient]);

  // Move without dragging (phones / keyboard): same mutation as a drop.
  const handleMove = useCallback(
    (leadId: string, status: Lead["status"], assignedTo: string | null) =>
      moveLead.mutate({ leadId, newStatus: status, currentAssignedTo: assignedTo }),
    [moveLead]
  );

  // Drag handlers
  const handleDragStart = useCallback(
    (event: DragStartEvent) => {
      setActiveDragId(String(event.active.id));
    },
    [setActiveDragId]
  );

  const handleDragEnd = useCallback(
    (event: DragEndEvent) => {
      const { active, over } = event;
      setActiveDragId(null);

      if (!over) return;

      const leadId = String(active.id);
      const newStatus = String(over.id);

      const lead = leads.find((l) => l.id === leadId);
      if (!lead || lead.status === newStatus) return;

      // Optimistic update (claims the lead if currently unassigned)
      moveLead.mutate({
        leadId,
        newStatus,
        currentAssignedTo: lead.assigned_to,
      });
    },
    [leads, moveLead, setActiveDragId]
  );

  const activeLead = activeDragId
    ? leads.find((l) => l.id === activeDragId)
    : null;

  if (isLoading && leads.length === 0) {
    return (
      <div className="flex items-center justify-center h-64">
        <Spinner className="size-8" />
      </div>
    );
  }

  // A failed load must not look like an empty pipeline.
  if (isError && leads.length === 0) {
    return (
      <div className="flex flex-col items-center justify-center h-64 text-center px-6">
        <p className="text-sm font-medium text-foreground">
          Couldn&apos;t load your leads
        </p>
        <p className="text-xs text-muted-foreground mt-1">
          Check your connection and try again.
        </p>
        <Button onClick={() => refetch()} className="mt-4">Retry</Button>
      </div>
    );
  }

  // First-run onboarding: no leads in the pipeline yet.
  if (!isLoading && leads.length === 0) {
    return (
      <div className="flex flex-col items-center justify-center h-full text-center px-6 animate-fade-in">
        <div className="mb-5 flex size-14 items-center justify-center rounded-2xl bg-primary/10">
          <Flame className="size-7 text-primary" />
        </div>
        <h2 className="text-lg font-bold text-foreground">
          {isAdmin
            ? "Your pipeline is empty — let's find some leads"
            : "No leads yet"}
        </h2>
        <p className="text-sm text-muted-foreground mt-2 max-w-md">
          {isAdmin
            ? "Run a scrape for a city and niche. CityPulse pulls local businesses, cleans them, and AI-scores each one so the hottest leads land in New Leads, ready to work."
            : "Your admin runs the scrapes. New leads appear here automatically as soon as they are scored."}
        </p>
        {isAdmin && (
          <Button onClick={openScrapeModal} className="mt-6">
            <Plus className="size-4" />
            Run your first scrape
          </Button>
        )}
      </div>
    );
  }

  // Filter leads: search text + heat minimum + tag match (all from the store).
  const filteredLeads = leads.filter((lead) => {
    if (filterHeatMin > 0 && lead.heat_score < filterHeatMin) return false;
    if (
      filterTags.length > 0 &&
      !filterTags.some((t) => (lead.tags ?? []).includes(t))
    ) {
      return false;
    }
    if (!searchQuery) return true;
    const lowerQuery = searchQuery.toLowerCase();
    const shop = lead.cleaned_shops;
    return (
      shop?.shop_name?.toLowerCase().includes(lowerQuery) ||
      shop?.city?.toLowerCase().includes(lowerQuery) ||
      shop?.phone?.includes(lowerQuery) ||
      lead.reasoning?.toLowerCase().includes(lowerQuery)
    );
  });

  return (
    <div className="flex flex-col h-full">
      {realtimeDown && (
        <div className="mb-2 text-xs text-warning bg-warning/10 border border-warning/20 rounded-lg px-3 py-1.5 flex items-center gap-2">
          <Spinner className="size-3" />
          Reconnecting… live updates paused (refreshing periodically)
        </div>
      )}
      <DndContext
        sensors={sensors}
        collisionDetection={closestCorners}
        onDragStart={handleDragStart}
        onDragEnd={handleDragEnd}
      >
        {/* Phones: stage switcher (one column at a time) */}
        <div
          role="tablist"
          aria-label="Pipeline stage"
          className="sticky top-0 z-10 mb-3 grid grid-cols-4 gap-1 rounded-lg bg-muted p-1 md:hidden"
        >
          {COLUMNS.map((c) => {
            const count = filteredLeads.filter((l) => l.status === c.id).length;
            return (
              <button
                key={c.id}
                role="tab"
                aria-selected={mobileStage === c.id}
                onClick={() => setMobileStage(c.id)}
                className={cn(
                  "rounded-md px-1 py-1.5 text-xs transition-colors",
                  mobileStage === c.id
                    ? "bg-card font-medium text-foreground shadow-sm"
                    : "text-muted-foreground"
                )}
              >
                {c.title} <span className="tabular-nums">{count}</span>
              </button>
            );
          })}
        </div>

        <div className="flex flex-1 items-start gap-3 overflow-x-auto pb-4">
          {COLUMNS.map((column) => (
            <KanbanColumn
              key={column.id}
              id={column.id}
              title={column.title}
              tint={column.tint}
              dot={column.dot}
              leads={filteredLeads.filter((l) => l.status === column.id)}
              onMove={handleMove}
              className={cn(
                "w-full",
                mobileStage === column.id ? "flex" : "hidden md:flex"
              )}
            />
          ))}
        </div>

        {/* Drag Overlay — floating card during drag */}
        <DragOverlay>
          {activeLead ? (
            <div className="rotate-1">
              <KanbanCard lead={activeLead} isDragging />
            </div>
          ) : null}
        </DragOverlay>
      </DndContext>
      
      {/* Pagination / Load More */}
      {leads.length >= limit && (
        <div className="py-4 flex justify-center shrink-0">
          <Button variant="outline" onClick={() => setLimit((l) => l + 50)} disabled={isLoading}>
            {isLoading && <Spinner className="size-4" />}
            Load more leads
          </Button>
        </div>
      )}
    </div>
  );
}
