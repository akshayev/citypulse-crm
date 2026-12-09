"use client";

export const dynamic = "force-dynamic";

import { LeadsList } from "@/components/leads/leads-list";
import { LeadsToolbar } from "@/components/leads/leads-toolbar";
import { BulkToolbar } from "@/components/kanban/bulk-toolbar";

/** Home: every lead, searchable and filterable. */
export default function LeadsPage() {
  return (
    <div>
      <LeadsToolbar view="list" />
      <LeadsList />
      <BulkToolbar />
    </div>
  );
}
