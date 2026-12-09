"use client";

export const dynamic = "force-dynamic";

import { KanbanBoard } from "@/components/kanban/kanban-board";
import { BulkToolbar } from "@/components/kanban/bulk-toolbar";
import { LeadsToolbar } from "@/components/leads/leads-toolbar";

/** The same leads, grouped by stage. */
export default function BoardPage() {
  return (
    <div className="flex h-full flex-col">
      <LeadsToolbar view="board" />
      <div className="min-h-0 flex-1">
        <KanbanBoard />
      </div>
      <BulkToolbar />
    </div>
  );
}
