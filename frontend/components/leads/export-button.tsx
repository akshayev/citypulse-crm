"use client";

import { useState } from "react";
import { Download } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { rowsToCsv, downloadCsv } from "@/lib/csv";
import { createClient } from "@/lib/supabase/client";
import { useRole } from "@/lib/hooks/use-role";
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

/**
 * Admins: export the current view (same search, filters and sort) to CSV.
 * export_leads checks the role and records the export in the audit log in the
 * same call, so no export goes unrecorded (Phase 9).
 */
export function ExportButton() {
  const { isAdmin } = useRole();
  const filters = useLeadFilters();
  const sort = useKanbanStore((s) => s.sortMode);
  const [busy, setBusy] = useState(false);
  if (!isAdmin) return null;

  async function handleExport() {
    setBusy(true);
    try {
      const { heatMin, ...rest } = filters;
      const { data, error } = await createClient().rpc("export_leads", {
        p: { ...rest, heat_min: heatMin, sort },
        p_limit: EXPORT_LIMIT,
      });
      if (error) throw new Error(error.message);
      const leads = (data ?? []) as Lead[];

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
      const capped = leads.length >= EXPORT_LIMIT ? ` (the first ${EXPORT_LIMIT})` : "";
      toast.success(`Exported ${leads.length} leads${capped}.`);
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Export failed.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <Button
      variant="outline"
      onClick={handleExport}
      disabled={busy}
      title="Download the leads in this view as a CSV file. Exports are recorded in the audit log."
    >
      {busy ? <Spinner /> : <Download className="size-4" />}
      Export CSV
    </Button>
  );
}
