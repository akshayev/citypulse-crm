"use client";

import { useDroppable } from "@dnd-kit/core";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { Spinner } from "@/components/ui/spinner";
import { useLeadSearch } from "@/lib/leads/data";
import type { STAGES } from "@/lib/leads/stages";
import type { Lead, LeadFilters, SortMode } from "@/lib/leads/types";
import { useKanbanStore } from "@/store/kanban-store";
import { cn } from "@/lib/utils";
import { KanbanCard } from "./kanban-card";

const PAGE = 30;

interface KanbanColumnProps {
  stage: (typeof STAGES)[number];
  filters: LeadFilters;
  sort: SortMode;
  count: number;
  onMove: (lead: Lead, status: Lead["status"]) => void;
}

/** Kanban column — one stage, with its own paged query. */
export function KanbanColumn({ stage, filters, sort, count, onMove }: KanbanColumnProps) {
  const { isOver, setNodeRef } = useDroppable({ id: stage.id });
  const { leads, isLoading, isError, refetch, hasNextPage, fetchNextPage, isFetchingNextPage } = useLeadSearch(
    { ...filters, statuses: [stage.id] },
    sort,
    PAGE
  );
  const pending = useKanbanStore((s) => s.pendingMoves);

  // Cards being saved show in their destination straight away.
  const arriving = Object.values(pending).filter((l) => l.status === stage.id);
  const shown = [...arriving, ...leads.filter((l) => !pending[l.id])];

  return (
    <section
      ref={setNodeRef}
      aria-label={`${stage.label}, ${count} leads`}
      data-testid={`column-${stage.id}`}
      className={cn(
        "flex max-h-full w-full flex-col rounded-xl border border-transparent transition-colors md:w-[272px] md:shrink-0",
        isOver && "border-primary/50"
      )}
      style={{ background: stage.tint }}
    >
      <div className="flex items-center gap-2 px-3 py-2.5">
        <span className={cn("size-2 rounded-full", stage.dot)} aria-hidden />
        <h3 className="text-sm font-semibold">{stage.label}</h3>
        <span className="rounded-full bg-background/70 px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
          {count}
        </span>
      </div>

      <div className="flex-1 space-y-2.5 overflow-y-auto px-2.5 pb-3">
        {isLoading ? (
          <Skeleton className="h-32 w-full" />
        ) : isError && shown.length === 0 ? (
          <div className="py-6 text-center text-xs text-muted-foreground">
            Couldn&apos;t load.
            <Button variant="link" size="sm" onClick={() => refetch()}>
              Retry
            </Button>
          </div>
        ) : shown.length === 0 ? (
          <p className="py-8 text-center text-xs text-muted-foreground">No leads here</p>
        ) : (
          shown.map((lead) => <KanbanCard key={lead.id} lead={lead} onMove={onMove} />)
        )}
        {hasNextPage && (
          <Button variant="ghost" size="sm" className="w-full" onClick={() => fetchNextPage()} disabled={isFetchingNextPage}>
            {isFetchingNextPage && <Spinner />}
            Load more
          </Button>
        )}
      </div>
    </section>
  );
}
