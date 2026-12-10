"use client";

import { useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { announceClaim } from "@/lib/leads/mutations";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import { Textarea } from "@/components/ui/textarea";
import { createClient } from "@/lib/supabase/client";
import { inDays, isPast } from "@/lib/leads/dates";
import {
  CHANNELS,
  OUTCOMES,
  suggestedStage,
  type Channel,
  type LostReason,
} from "@/lib/leads/outcomes";
import { STAGES, isClosed, type LeadStatus } from "@/lib/leads/stages";
import type { Lead } from "@/lib/leads/types";
import { Chip } from "./chip";
import { FollowUpFields } from "./follow-up-fields";
import { LostReasonFields } from "./stage-change";

/**
 * What happened on a call, WhatsApp or visit: the result, the stage and the next
 * step. Used in a dialog on the lead page and inline in the Today session.
 */
export function OutcomeForm({
  lead,
  initialChannel,
  onSaved,
  onCancel,
  onTaken,
}: {
  lead: Lead;
  initialChannel: Channel;
  onSaved: () => void;
  onCancel: () => void;
  /** The database refused because a teammate has taken the lead. */
  onTaken?: () => void;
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
    : !closed && (!followUp || isPast(followUp))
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
      if (!lead.assigned_to) announceClaim();
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      queryClient.invalidateQueries({ queryKey: ["lead-activity", lead.id] });
      onSaved();
    } catch (e) {
      const err = e as { message?: string; code?: string };
      if (err.code === "42501" && onTaken) onTaken();
      else toast.error(err.message || "Couldn't save. Try again.");
    } finally {
      setSaving(false);
    }
  }

  return (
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
              <FollowUpFields value={followUp} onChange={setFollowUp} />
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
              <Button type="button" variant="ghost" onClick={onCancel}>
                Cancel
              </Button>
              <Button type="submit" disabled={!!missing || saving}>
                {saving && <Spinner className="text-primary-foreground" />}
                Save
              </Button>
            </div>
          </div>
        </form>
  );
}

export function OutcomeDialog({
  lead,
  initialChannel,
  onClose,
}: {
  lead: Lead;
  initialChannel: Channel;
  onClose: () => void;
}) {
  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-h-[90dvh] max-w-md overflow-y-auto">
        <DialogHeader>
          <DialogTitle>Log the result</DialogTitle>
          <DialogDescription>{lead.cleaned_shops?.shop_name}</DialogDescription>
        </DialogHeader>
        <OutcomeForm lead={lead} initialChannel={initialChannel} onSaved={onClose} onCancel={onClose} />
      </DialogContent>
    </Dialog>
  );
}
