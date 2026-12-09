"use client";

import { useDroppable } from "@dnd-kit/core";
import { cn } from "@/lib/utils";
import { KanbanCard } from "./kanban-card";
import type { Lead } from "./kanban-board";

interface KanbanColumnProps {
  id: string;
  title: string;
  /** CSS colour for the soft column tint. */
  tint: string;
  /** Tailwind class for the stage dot. */
  dot: string;
  leads: Lead[];
  onMove: (leadId: string, status: Lead["status"], assignedTo: string | null) => void;
  /** Phones show one column at a time. */
  className?: string;
}

/** Kanban column — a droppable stage with soft tint, dot and count. */
export function KanbanColumn({ id, title, tint, dot, leads, onMove, className }: KanbanColumnProps) {
  const { isOver, setNodeRef } = useDroppable({ id });

  return (
    <section
      ref={setNodeRef}
      aria-label={`${title}, ${leads.length} leads`}
      data-testid={`column-${id}`}
      className={cn(
        "flex min-w-0 flex-col rounded-xl border border-transparent transition-colors md:min-w-[250px] md:flex-1",
        isOver && "border-primary/50",
        className
      )}
      style={{ background: tint }}
    >
      <div className="flex items-center gap-2 px-3 py-2.5">
        <span className={cn("size-2 rounded-full", dot)} aria-hidden />
        <h3 className="text-sm font-semibold text-foreground">{title}</h3>
        <span className="rounded-full bg-background/70 px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
          {leads.length}
        </span>
      </div>

      <div className="flex-1 space-y-2.5 overflow-y-auto px-2.5 pb-3">
        {leads.length === 0 ? (
          <p className="py-8 text-center text-xs text-muted-foreground">No leads here</p>
        ) : (
          leads.map((lead) => <KanbanCard key={lead.id} lead={lead} onMove={onMove} />)
        )}
      </div>
    </section>
  );
}
