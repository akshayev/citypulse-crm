"use client";

import { useCallback, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { LOST_REASONS, type LostReason } from "@/lib/leads/outcomes";
import { setLeadStage, type StageExtras } from "@/lib/leads/mutations";
import { type LeadStatus, stageOf } from "@/lib/leads/stages";
import type { Lead } from "@/lib/leads/types";
import { useKanbanStore } from "@/store/kanban-store";
import { cn } from "@/lib/utils";

/** Pick a lost reason (and note). Shared by single and bulk "move to Lost". */
export function LostReasonFields({
  reason,
  onReason,
  note,
  onNote,
}: {
  reason: LostReason | null;
  onReason: (r: LostReason) => void;
  note: string;
  onNote: (n: string) => void;
}) {
  return (
    <div className="space-y-3">
      <fieldset>
        <legend className="mb-2 text-sm font-medium">Why was it lost?</legend>
        <div className="flex flex-wrap gap-1.5">
          {LOST_REASONS.map((r) => (
            <button
              key={r.id}
              type="button"
              aria-pressed={reason === r.id}
              onClick={() => onReason(r.id)}
              className={cn(
                "rounded-full border px-3 py-1.5 text-xs transition-colors",
                reason === r.id ? "border-primary bg-primary text-primary-foreground" : "hover:bg-accent"
              )}
            >
              {r.label}
            </button>
          ))}
        </div>
      </fieldset>
      <div className="space-y-1.5">
        <Label htmlFor="lost-note">Note (optional)</Label>
        <Textarea id="lost-note" value={note} onChange={(e) => onNote(e.target.value)} maxLength={500} rows={2} />
      </div>
    </div>
  );
}

function StageDialog({
  lead,
  status,
  onCancel,
  onConfirm,
}: {
  lead: Lead;
  status: "won" | "lost";
  onCancel: () => void;
  onConfirm: (extras: StageExtras) => void;
}) {
  const [reason, setReason] = useState<LostReason | null>(null);
  const [note, setNote] = useState("");
  const [value, setValue] = useState("");
  const name = lead.cleaned_shops?.shop_name || "this lead";

  return (
    <Dialog open onOpenChange={(o) => !o && onCancel()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>
            Move {name} to {stageOf(status).label}
          </DialogTitle>
          <DialogDescription>
            {status === "won" ? "Nice work. Add the deal value if you know it." : "This helps the team learn what works."}
          </DialogDescription>
        </DialogHeader>
        <form
          className="space-y-4"
          onSubmit={(e) => {
            e.preventDefault();
            if (status === "lost") {
              if (!reason) return;
              onConfirm({ lost_reason: reason, lost_note: note.trim() || null });
            } else {
              const n = Number(value);
              onConfirm(value.trim() && n >= 0 ? { deal_value: n } : {});
            }
          }}
        >
          {status === "lost" ? (
            <LostReasonFields reason={reason} onReason={setReason} note={note} onNote={setNote} />
          ) : (
            <div className="space-y-1.5">
              <Label htmlFor="deal-value">Deal value (₹, optional)</Label>
              <Input
                id="deal-value"
                type="number"
                min={0}
                inputMode="numeric"
                value={value}
                onChange={(e) => setValue(e.target.value)}
                placeholder="e.g. 15000"
              />
            </div>
          )}
          <div className="flex justify-end gap-2">
            <Button type="button" variant="ghost" onClick={onCancel}>
              Cancel
            </Button>
            <Button type="submit" disabled={status === "lost" && !reason}>
              Move to {stageOf(status).label}
            </Button>
          </div>
        </form>
      </DialogContent>
    </Dialog>
  );
}

/**
 * Change a lead's stage from anywhere. Won and Lost ask for details first; the
 * card shows in its new column immediately and snaps back if saving fails.
 * Render `dialog` somewhere in the calling component.
 */
export function useStageChange() {
  const queryClient = useQueryClient();
  const setPendingMove = useKanbanStore((s) => s.setPendingMove);
  const clearPendingMove = useKanbanStore((s) => s.clearPendingMove);
  const [asking, setAsking] = useState<{ lead: Lead; status: "won" | "lost" } | null>(null);

  const apply = useCallback(
    async (lead: Lead, status: LeadStatus, extras: StageExtras = {}) => {
      setPendingMove({ ...lead, status });
      try {
        await setLeadStage(lead, status, extras);
      } catch (e) {
        toast.error(e instanceof Error ? e.message : "Failed to move lead.");
      } finally {
        await queryClient.invalidateQueries({ queryKey: ["leads"] });
        clearPendingMove(lead.id);
      }
    },
    [queryClient, setPendingMove, clearPendingMove]
  );

  const requestStage = useCallback(
    (lead: Lead, status: LeadStatus) => {
      if (lead.status === status) return;
      if (status === "won" || status === "lost") setAsking({ lead, status });
      else void apply(lead, status);
    },
    [apply]
  );

  const dialog = asking ? (
    <StageDialog
      key={`${asking.lead.id}-${asking.status}`}
      lead={asking.lead}
      status={asking.status}
      onCancel={() => setAsking(null)}
      onConfirm={(extras) => {
        setAsking(null);
        void apply(asking.lead, asking.status, extras);
      }}
    />
  ) : null;

  return { requestStage, dialog };
}
