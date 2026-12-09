"use client";

import { useState } from "react";
import {
  DndContext,
  DragOverlay,
  closestCorners,
  KeyboardSensor,
  MouseSensor,
  TouchSensor,
  useSensor,
  useSensors,
  type DragEndEvent,
  type DragStartEvent,
} from "@dnd-kit/core";
import { sortableKeyboardCoordinates } from "@dnd-kit/sortable";
import { LeadsEmpty } from "@/components/leads/leads-empty";
import { useStageChange } from "@/components/leads/stage-change";
import { useIsDesktop } from "@/lib/hooks/use-is-desktop";
import { useLeadFilters } from "@/lib/hooks/use-lead-filters";
import { useLeadCounts } from "@/lib/leads/data";
import { STAGES, type LeadStatus } from "@/lib/leads/stages";
import type { Lead } from "@/lib/leads/types";
import { useKanbanStore } from "@/store/kanban-store";
import { cn } from "@/lib/utils";
import { KanbanCard } from "./kanban-card";
import { KanbanColumn } from "./kanban-column";

/**
 * Pipeline board (drag a card to change its stage). Phones show one stage at a
 * time and use the card's Move menu instead of dragging.
 */
export function KanbanBoard() {
  const filters = useLeadFilters();
  const sort = useKanbanStore((s) => s.sortMode);
  const setActiveDragId = useKanbanStore((s) => s.setActiveDragId);
  const [activeLead, setActiveLead] = useState<Lead | null>(null);
  const [mobileStage, setMobileStage] = useState<LeadStatus>("new");
  const isDesktop = useIsDesktop();
  const { byStatus, total, isSuccess } = useLeadCounts(filters);
  const { requestStage, dialog } = useStageChange();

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

  function handleDragStart(event: DragStartEvent) {
    setActiveDragId(String(event.active.id));
    setActiveLead((event.active.data.current?.lead as Lead) ?? null);
  }

  function handleDragEnd(event: DragEndEvent) {
    setActiveDragId(null);
    setActiveLead(null);
    const lead = event.active.data.current?.lead as Lead | undefined;
    if (event.over && lead) requestStage(lead, String(event.over.id) as LeadStatus);
  }

  const noFilters = !filters.q && !filters.tags.length && !filters.city && !filters.niche && !filters.due;
  if (isSuccess && total === 0 && noFilters && filters.owner === "any" && !filters.heatMin) {
    return <LeadsEmpty filtered={false} />;
  }

  const stages = isDesktop ? STAGES : STAGES.filter((s) => s.id === mobileStage);

  return (
    <div className="flex h-full flex-col">
      <DndContext sensors={sensors} collisionDetection={closestCorners} onDragStart={handleDragStart} onDragEnd={handleDragEnd}>
        {/* Phones: stage switcher (one column at a time) */}
        <div
          role="tablist"
          aria-label="Board stage"
          className="sticky top-0 z-10 mb-3 flex gap-1 overflow-x-auto rounded-lg bg-muted p-1 md:hidden"
        >
          {STAGES.map((s) => (
            <button
              key={s.id}
              role="tab"
              aria-selected={mobileStage === s.id}
              onClick={() => setMobileStage(s.id)}
              className={cn(
                "shrink-0 whitespace-nowrap rounded-md px-3 py-1.5 text-xs transition-colors",
                mobileStage === s.id ? "bg-card font-medium text-foreground shadow-sm" : "text-muted-foreground"
              )}
            >
              {s.label} <span className="tabular-nums">{byStatus[s.id] ?? 0}</span>
            </button>
          ))}
        </div>

        <div className="flex min-h-0 flex-1 items-start gap-3 overflow-x-auto pb-2">
          {stages.map((stage) => (
            <KanbanColumn
              key={stage.id}
              stage={stage}
              filters={filters}
              sort={sort}
              count={byStatus[stage.id] ?? 0}
              onMove={requestStage}
            />
          ))}
        </div>

        <DragOverlay>
          {activeLead ? (
            <div className="rotate-1">
              <KanbanCard lead={activeLead} isDragging />
            </div>
          ) : null}
        </DragOverlay>
      </DndContext>
      {dialog}
    </div>
  );
}
