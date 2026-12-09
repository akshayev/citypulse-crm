"use client";

import { useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import { Textarea } from "@/components/ui/textarea";
import { createClient } from "@/lib/supabase/client";
import { followUpLabel, inDays } from "@/lib/leads/dates";
import {
  CHANNELS,
  OUTCOMES,
  suggestedStage,
  type Channel,
  type LostReason,
} from "@/lib/leads/outcomes";
import { STAGES, isClosed, type LeadStatus } from "@/lib/leads/stages";
import type { Lead } from "@/lib/leads/types";
import { cn } from "@/lib/utils";
import { LostReasonFields } from "./stage-change";

const QUICK = [
  { days: 1, label: "Tomorrow" },
  { days: 3, label: "3 days" },
  { days: 7, label: "1 week" },
];

function Chip({ active, onClick, children }: { active: boolean; onClick: () => void; children: React.ReactNode }) {
  return (
    <button
      type="button"
      aria-pressed={active}
      onClick={onClick}
      className={cn(
        "rounded-full border px-3 py-1.5 text-xs transition-colors",
        active ? "border-primary bg-primary text-primary-foreground" : "hover:bg-accent"
      )}
    >
      {children}
    </button>
  );
}

/** Log a call, WhatsApp or visit: what happened, the stage and the next step. */
export function OutcomeDialog({
  lead,
  initialChannel,
  onClose,
}: {
  lead: Lead;
  initialChannel: Channel;
  onClose: () => void;
}) {
  const queryClient = useQueryClient();
  const [channel, setChannel] = useState<Channel>(initialChannel);
  const [outcomeId, setOutcomeId] = useState<string | null>(null);
  const [note, setNote] = useState("");
  const [stage, setStage] = useState<LeadStatus>(suggestedStage(lead.status, undefined));
  const [followUp, setFollowUp] = useState<Date | null>(null);
  const [lostReason, setLostReason] = useState<LostReason | null>(null);
  const [lostNote, setLostNote] = useState("");
  const [dealValue, setDealValue] = useState("");
  const [saving, setSaving] = useState(false);

  const closed = isClosed(stage);
  const missing = !outcomeId
    ? "Pick what happened."
    : !closed && !followUp
      ? "Set the next follow-up."
      : stage === "lost" && !lostReason
        ? "Choose why it was lost."
        : null;

  function pickOutcome(id: string) {
    const outcome = OUTCOMES[channel].find((o) => o.id === id);
    setOutcomeId(id);
    setStage(suggestedStage(lead.status, outcome));
    setFollowUp(outcome?.followUpDays ? inDays(outcome.followUpDays) : null);
    setLostReason(outcome?.lostReason ?? null);
  }

  async function save() {
    if (missing || !outcomeId) return;
    setSaving(true);
    try {
      const { error } = await createClient().rpc("log_lead_outcome", {
        p_lead: lead.id,
        p_channel: channel,
        p_outcome: outcomeId,
        p_note: note.trim() || null,
        p_next_follow_up: closed ? null : followUp!.toISOString(),
        p_status: stage,
        p_lost_reason: stage === "lost" ? lostReason : null,
        p_lost_note: stage === "lost" ? lostNote.trim() || null : null,
        p_deal_value: stage === "won" && dealValue.trim() ? Number(dealValue) : null,
      });
      if (error) throw error;
      toast.success("Logged.");
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      queryClient.invalidateQueries({ queryKey: ["lead-activity", lead.id] });
      onClose();
    } catch (e) {
      toast.error((e as { message?: string }).message || "Couldn't save. Try again.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-h-[90dvh] max-w-md overflow-y-auto">
        <DialogHeader>
          <DialogTitle>Log the result</DialogTitle>
          <DialogDescription>{lead.cleaned_shops?.shop_name}</DialogDescription>
        </DialogHeader>

        <form
          className="space-y-4"
          onSubmit={(e) => {
            e.preventDefault();
            void save();
          }}
        >
          <div className="flex gap-1.5" role="group" aria-label="How did you contact them?">
            {CHANNELS.map((c) => (
              <Chip
                key={c.id}
                active={channel === c.id}
                onClick={() => {
                  setChannel(c.id);
                  setOutcomeId(null);
                }}
              >
                {c.label}
              </Chip>
            ))}
          </div>

          <fieldset>
            <legend className="mb-2 text-sm font-medium">What happened?</legend>
            <div className="flex flex-wrap gap-1.5">
              {OUTCOMES[channel].map((o) => (
                <Chip key={o.id} active={outcomeId === o.id} onClick={() => pickOutcome(o.id)}>
                  {o.label}
                </Chip>
              ))}
            </div>
          </fieldset>

          <div className="space-y-1.5">
            <Label htmlFor="outcome-note">Note (optional)</Label>
            <Textarea
              id="outcome-note"
              rows={2}
              maxLength={2000}
              value={note}
              onChange={(e) => setNote(e.target.value)}
              placeholder="e.g. Owner is in after 5pm"
            />
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="outcome-stage">Stage</Label>
            <select
              id="outcome-stage"
              value={stage}
              onChange={(e) => setStage(e.target.value as LeadStatus)}
              className="h-9 w-full rounded-md border border-input bg-background px-3 text-sm outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40"
            >
              {STAGES.filter((s) => s.id !== "new").map((s) => (
                <option key={s.id} value={s.id}>
                  {s.label}
                </option>
              ))}
            </select>
          </div>

          {!closed && (
            <fieldset>
              <legend className="mb-2 text-sm font-medium">Next follow-up</legend>
              <div className="flex flex-wrap items-center gap-1.5">
                {QUICK.map((q) => (
                  <Chip
                    key={q.days}
                    active={followUp?.getTime() === inDays(q.days).getTime()}
                    onClick={() => setFollowUp(inDays(q.days))}
                  >
                    {q.label}
                  </Chip>
                ))}
                <Input
                  type="date"
                  aria-label="Pick a follow-up date"
                  min={inDays(1).toLocaleDateString("en-CA")}
                  value={followUp ? followUp.toLocaleDateString("en-CA") : ""}
                  onChange={(e) => setFollowUp(e.target.value ? new Date(`${e.target.value}T10:00:00`) : null)}
                  className="h-8 w-40 text-xs"
                />
              </div>
              {followUp && <p className="mt-1.5 text-xs text-muted-foreground">{followUpLabel(followUp.toISOString())}</p>}
            </fieldset>
          )}

          {stage === "lost" && (
            <LostReasonFields reason={lostReason} onReason={setLostReason} note={lostNote} onNote={setLostNote} />
          )}
          {stage === "won" && (
            <div className="space-y-1.5">
              <Label htmlFor="outcome-value">Deal value (₹, optional)</Label>
              <Input
                id="outcome-value"
                type="number"
                min={0}
                inputMode="numeric"
                value={dealValue}
                onChange={(e) => setDealValue(e.target.value)}
              />
            </div>
          )}

          <div className="flex items-center justify-between gap-2">
            <p className="text-xs text-muted-foreground" aria-live="polite">
              {missing}
            </p>
            <div className="flex gap-2">
              <Button type="button" variant="ghost" onClick={onClose}>
                Cancel
              </Button>
              <Button type="submit" disabled={!!missing || saving}>
                {saving && <Spinner className="text-primary-foreground" />}
                Save
              </Button>
            </div>
          </div>
        </form>
      </DialogContent>
    </Dialog>
  );
}
