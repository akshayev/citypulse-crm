"use client";

import { useState } from "react";
import { Download } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { rowsToCsv, downloadCsv } from "@/lib/csv";
import { searchLeads } from "@/lib/leads/data";
import { lostReasonLabel, outcomeLabel } from "@/lib/leads/outcomes";
import { stageOf } from "@/lib/leads/stages";
import type { Lead } from "@/lib/leads/types";
import { useLeadFilters } from "@/lib/hooks/use-lead-filters";
import { useKanbanStore } from "@/store/kanban-store";

const HEADERS = [
  "Shop Name",
  "Phone",
  "Website",
  "Address",
  "City",
  "Rating",
  "Reviews",
  "Heat Score",
  "Stage",
  "Next Follow-up",
  "Last Contacted",
  "Last Outcome",
  "Lost Reason",
  "Deal Value",
  "Tags",
  "Reasoning",
  "Created At",
];

const EXPORT_LIMIT = 5000;
const PAGE = 200;

/** Exports the current view (same search, filters and sort) to CSV. */
export function ExportButton() {
  const filters = useLeadFilters();
  const sort = useKanbanStore((s) => s.sortMode);
  const [busy, setBusy] = useState(false);

  async function handleExport() {
    setBusy(true);
    try {
      const leads: Lead[] = [];
      let total = 0;
      do {
        const page = await searchLeads({ ...filters, sort, limit: PAGE, offset: leads.length });
        total = page.total || total;
        if (page.leads.length === 0) break;
        leads.push(...page.leads);
      } while (leads.length < Math.min(total, EXPORT_LIMIT));

      if (leads.length === 0) {
        toast.info("No leads match this view.");
        return;
      }

      const rows = leads.map((l) => {
        const s = l.cleaned_shops;
        return [
          s?.shop_name,
          s?.phone,
          s?.website,
          s?.address,
          s?.city,
          s?.rating,
          s?.review_count,
          l.heat_score,
          stageOf(l.status).label,
          l.next_follow_up_at,
          l.last_contacted_at,
          outcomeLabel(l.last_outcome),
          l.lost_reason ? lostReasonLabel(l.lost_reason) : null,
          l.deal_value,
          l.tags,
          l.reasoning,
          l.created_at,
        ];
      });

      const stamp = new Date().toISOString().slice(0, 10);
      downloadCsv(`citypulse-leads-${stamp}.csv`, rowsToCsv(HEADERS, rows));
      const capped = total > leads.length ? ` (first ${leads.length} of ${total})` : "";
      toast.success(`Exported ${leads.length} leads${capped}.`);
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Export failed.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <Button variant="outline" onClick={handleExport} disabled={busy}>
      {busy ? <Spinner /> : <Download className="size-4" />}
      Export CSV
    </Button>
  );
}
