"use client";

import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Hand, Undo2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Spinner } from "@/components/ui/spinner";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { assignLeads, claimLead, releaseLead } from "@/lib/leads/mutations";
import { displayName, useTeam, useTeamOptions } from "@/lib/team/data";
import type { Lead } from "@/lib/leads/types";

/** "You", the owner's name, or "Unassigned". */
export function useOwnerLabel(lead: Pick<Lead, "assigned_to" | "owner_name">) {
  const { user } = useCurrentUser();
  const { data: team } = useTeam();
  if (!lead.assigned_to) return "Unassigned";
  if (lead.assigned_to === user?.id) return "You";
  return lead.owner_name || displayName(team?.find((t) => t.id === lead.assigned_to));
}

/**
 * Who owns the lead, and what you can do about it:
 *   admin → pick anyone (or Unassigned)
 *   rep   → Claim an unassigned lead, Release your own
 */
export function OwnerControl({ lead }: { lead: Lead }) {
  const queryClient = useQueryClient();
  const { user } = useCurrentUser();
  const isAdminUser = user?.role === "admin";
  const people = useTeamOptions(user?.id, isAdminUser);
  const [confirmRelease, setConfirmRelease] = useState(false);
  const label = useOwnerLabel(lead);
  const isAdmin = isAdminUser;
  const mine = !!user && lead.assigned_to === user.id;

  const refresh = () => {
    queryClient.invalidateQueries({ queryKey: ["leads"] });
    queryClient.invalidateQueries({ queryKey: ["lead-activity", lead.id] });
    queryClient.invalidateQueries({ queryKey: ["team", "admin"] });
  };

  const change = useMutation({
    mutationFn: async (action: { kind: "claim" } | { kind: "release" } | { kind: "assign"; to: string | null }) => {
      if (action.kind === "claim") return claimLead(lead.id);
      if (action.kind === "release") return releaseLead(lead.id);
      return assignLeads([lead.id], action.to);
    },
    onSuccess: (_d, action) => {
      refresh();
      if (action.kind === "claim") toast.success("Claimed — this lead is now yours.");
      else if (action.kind === "release") toast.success("Put back in the pool.");
      else toast.success(action.to ? `Assigned to ${people.find((t) => t.id === action.to)?.label ?? "a teammate"}.` : "Moved to the pool.");
    },
    onError: (e) => {
      refresh();
      toast.error(e instanceof Error ? e.message : "Couldn't change the owner.");
    },
  });

  if (isAdmin) {
    // Deactivated people can still own won/lost leads; list them only then.
    const options = people.filter((t) => t.active || t.id === lead.assigned_to);
    return (
      <label className="inline-flex items-center gap-1.5 text-sm">
        <span className="text-muted-foreground">Owner</span>
        <select
          aria-label="Owner"
          data-testid="owner-select"
          value={lead.assigned_to ?? ""}
          disabled={change.isPending}
          onChange={(e) => change.mutate({ kind: "assign", to: e.target.value || null })}
          className="h-8 max-w-48 rounded-md border border-input bg-background px-2 text-sm font-medium outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40"
        >
          <option value="">Unassigned</option>
          {options.map((t) => (
            <option key={t.id} value={t.id}>
              {t.label}
              {t.isMe ? " (you)" : ""}
              {t.active ? "" : " (deactivated)"}
            </option>
          ))}
        </select>
        {change.isPending && <Spinner />}
      </label>
    );
  }

  return (
    <div className="inline-flex items-center gap-2 text-sm">
      <span className="text-muted-foreground">
        Owner: <span className="font-medium text-foreground">{label}</span>
      </span>
      {!lead.assigned_to && (
        <Button size="sm" variant="outline" disabled={change.isPending} onClick={() => change.mutate({ kind: "claim" })}>
          {change.isPending ? <Spinner /> : <Hand className="size-3.5" />} Claim
        </Button>
      )}
      {mine && (
        <>
          <Button size="sm" variant="ghost" disabled={change.isPending} onClick={() => setConfirmRelease(true)}>
            <Undo2 className="size-3.5" /> Release
          </Button>
          <AlertDialog open={confirmRelease} onOpenChange={setConfirmRelease}>
            <AlertDialogContent>
              <AlertDialogHeader>
                <AlertDialogTitle>Put this lead back in the pool?</AlertDialogTitle>
                <AlertDialogDescription>
                  Any teammate can then claim it. Its history and follow-up stay with the lead.
                </AlertDialogDescription>
              </AlertDialogHeader>
              <AlertDialogFooter>
                <AlertDialogCancel>Keep it</AlertDialogCancel>
                <AlertDialogAction onClick={() => change.mutate({ kind: "release" })}>Release</AlertDialogAction>
              </AlertDialogFooter>
            </AlertDialogContent>
          </AlertDialog>
        </>
      )}
    </div>
  );
}
