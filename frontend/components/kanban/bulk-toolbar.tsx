"use client";

import { useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Hand, MoveRight, X, Tag, Trash2, UserRound } from "lucide-react";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { LostReasonFields } from "@/components/leads/stage-change";
import type { LostReason } from "@/lib/leads/outcomes";
import { STAGES, type LeadStatus } from "@/lib/leads/stages";
import { createClient } from "@/lib/supabase/client";
import { useKanbanStore } from "@/store/kanban-store";
import { useRole } from "@/lib/hooks/use-role";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { assignLeads, claimLead } from "@/lib/leads/mutations";
import { useTeamOptions } from "@/lib/team/data";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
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

interface SelectedLead {
  id: string;
  assigned_to: string | null;
  tags: string[] | null;
}

/**
 * Bulk-action toolbar (D2). Appears when leads are multi-selected. Applies
 * changes per-lead with the same claim-on-action semantics as drag (an
 * unassigned lead gets assigned to the actor so RLS WITH CHECK passes).
 */
export function BulkToolbar() {
  const { selectedIds, clearSelection } = useKanbanStore();
  const queryClient = useQueryClient();
  const [busy, setBusy] = useState(false);
  const [tagText, setTagText] = useState("");
  const { isAdmin } = useRole();
  const { user } = useCurrentUser();
  const people = useTeamOptions(user?.id, isAdmin);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [askLost, setAskLost] = useState(false);
  const [reason, setReason] = useState<LostReason | null>(null);
  const [note, setNote] = useState("");

  if (selectedIds.length === 0) return null;

  async function applyToSelected(
    buildUpdate: (lead: SelectedLead) => Record<string, unknown>
  ) {
    setBusy(true);
    try {
      const supabase = createClient();
      const {
        data: { user },
      } = await supabase.auth.getUser();
      if (!user) {
        toast.error("Not signed in.");
        return;
      }
      const { data: rows, error } = await supabase
        .from("crm_leads")
        .select("id, assigned_to, tags")
        .in("id", selectedIds);
      if (error || !rows) {
        toast.error("Failed to load selected leads.");
        return;
      }
      const results = await Promise.all(
        (rows as SelectedLead[]).map(async (lead) => {
          const update = buildUpdate(lead);
          // Claim-on-action: an unassigned lead must become ours or RLS rejects.
          if (!lead.assigned_to) update.assigned_to = user.id;
          // Select back the row so an RLS-blocked 0-row update (no error) is
          // correctly counted as a failure, not a silent success.
          const { data: upRows, error: upErr } = await supabase
            .from("crm_leads")
            .update(update)
            .eq("id", lead.id)
            .select("id");
          return !upErr && (upRows?.length ?? 0) > 0;
        })
      );
      const ok = results.filter(Boolean).length;
      if (ok < rows.length) {
        toast.warning(`Updated ${ok}/${rows.length} (some weren't permitted).`);
      } else {
        toast.success(`Updated ${ok} lead(s).`);
      }
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      clearSelection();
    } finally {
      setBusy(false);
    }
  }

  function refreshAfterOwnerChange() {
    queryClient.invalidateQueries({ queryKey: ["leads"] });
    queryClient.invalidateQueries({ queryKey: ["team", "admin"] });
    clearSelection();
  }

  async function assignTo(to: string | null) {
    setBusy(true);
    try {
      const n = await assignLeads(selectedIds, to);
      const who = to ? (people.find((t) => t.id === to)?.label ?? "a teammate") : "the pool";
      toast.success(`${n} lead${n === 1 ? "" : "s"} moved to ${who}.`);
      refreshAfterOwnerChange();
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't assign the leads.");
    } finally {
      setBusy(false);
    }
  }

  async function claimSelected() {
    setBusy(true);
    try {
      const results = await Promise.allSettled(selectedIds.map((id) => claimLead(id)));
      const ok = results.filter((r) => r.status === "fulfilled").length;
      if (ok === results.length) toast.success(`Claimed ${ok} lead${ok === 1 ? "" : "s"}.`);
      else toast.warning(`Claimed ${ok} of ${results.length}. A teammate took the rest.`);
      refreshAfterOwnerChange();
    } finally {
      setBusy(false);
    }
  }

  async function setStatus(status: LeadStatus) {
    if (status === "lost") {
      setAskLost(true);
      return;
    }
    await applyToSelected(() => ({ status }));
  }

  async function moveToLost() {
    if (!reason) return;
    setAskLost(false);
    await applyToSelected(() => ({ status: "lost", lost_reason: reason, lost_note: note.trim() || null }));
    setReason(null);
    setNote("");
  }

  async function addTag() {
    const tag = tagText.trim().toLowerCase();
    if (!tag) return;
    setTagText("");
    await applyToSelected((lead) => ({
      tags: Array.from(new Set([...(lead.tags ?? []), tag])),
    }));
  }

  async function deleteSelected() {
    setBusy(true);
    try {
      const supabase = createClient();
      const { data, error } = await supabase
        .from("crm_leads")
        .delete()
        .in("id", selectedIds)
        .select("id");
      if (error) {
        toast.error(error.message);
        return;
      }
      const n = data?.length ?? 0;
      if (n === 0) toast.warning("Nothing deleted (not permitted).");
      else toast.success(`Deleted ${n} lead(s).`);
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      clearSelection();
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <div
        role="toolbar"
        aria-label="Bulk actions"
        className="fixed inset-x-3 bottom-20 z-40 mx-auto flex max-w-fit flex-wrap items-center gap-3 rounded-xl border bg-card px-4 py-3 shadow-xl md:bottom-6"
      >
        <span className="text-sm font-medium text-foreground">{selectedIds.length} selected</span>

        <DropdownMenu>
          <DropdownMenuTrigger asChild>
            <Button variant="outline" size="sm" disabled={busy}>
              <MoveRight className="size-3.5" /> Move to…
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent>
            {STAGES.map((st) => (
              <DropdownMenuItem key={st.id} onSelect={() => setStatus(st.id)}>
                <span className={`size-2 rounded-full ${st.dot}`} aria-hidden /> {st.label}
              </DropdownMenuItem>
            ))}
          </DropdownMenuContent>
        </DropdownMenu>

        {isAdmin ? (
          <DropdownMenu>
            <DropdownMenuTrigger asChild>
              <Button variant="outline" size="sm" disabled={busy}>
                <UserRound className="size-3.5" /> Assign to…
              </Button>
            </DropdownMenuTrigger>
            <DropdownMenuContent>
              <DropdownMenuItem onSelect={() => assignTo(null)}>Unassigned (pool)</DropdownMenuItem>
              {people
                .filter((t) => t.active)
                .map((t) => (
                  <DropdownMenuItem key={t.id} onSelect={() => assignTo(t.id)}>
                    {t.label}
                    {t.isMe ? " (you)" : ""}
                  </DropdownMenuItem>
                ))}
            </DropdownMenuContent>
          </DropdownMenu>
        ) : (
          <Button variant="outline" size="sm" disabled={busy} onClick={claimSelected}>
            <Hand className="size-3.5" /> Claim
          </Button>
        )}

        <form
          onSubmit={(e) => {
            e.preventDefault();
            addTag();
          }}
          className="flex items-center gap-1.5"
        >
          <div className="relative">
            <Tag className="absolute left-2 top-1/2 size-3 -translate-y-1/2 text-muted-foreground" />
            <Input
              value={tagText}
              onChange={(e) => setTagText(e.target.value)}
              maxLength={40}
              placeholder="Add tag"
              aria-label="Tag to add"
              className="h-8 w-28 pl-7 text-xs"
            />
          </div>
          <Button type="submit" variant="secondary" size="sm" disabled={busy || !tagText.trim()}>
            Apply
          </Button>
        </form>

        {isAdmin && (
          <Button
            variant="ghost"
            size="sm"
            onClick={() => setConfirmDelete(true)}
            disabled={busy}
            className="text-destructive hover:bg-destructive/10 hover:text-destructive"
          >
            <Trash2 className="size-3.5" /> Delete
          </Button>
        )}

        <Button variant="ghost" size="icon" className="size-8" onClick={clearSelection} disabled={busy} aria-label="Clear selection">
          <X className="size-4" />
        </Button>
      </div>

      <Dialog open={askLost} onOpenChange={setAskLost}>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>
              Move {selectedIds.length} lead{selectedIds.length === 1 ? "" : "s"} to Lost
            </DialogTitle>
            <DialogDescription>The same reason is saved on each of them.</DialogDescription>
          </DialogHeader>
          <LostReasonFields reason={reason} onReason={setReason} note={note} onNote={setNote} />
          <div className="flex justify-end gap-2">
            <Button variant="ghost" onClick={() => setAskLost(false)}>
              Cancel
            </Button>
            <Button onClick={moveToLost} disabled={!reason || busy}>
              Move to Lost
            </Button>
          </div>
        </DialogContent>
      </Dialog>

      <AlertDialog open={confirmDelete} onOpenChange={setConfirmDelete}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Delete {selectedIds.length} lead{selectedIds.length === 1 ? "" : "s"}?</AlertDialogTitle>
            <AlertDialogDescription>
              This permanently removes them and their notes. It cannot be undone.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction className="bg-destructive text-white hover:bg-destructive/90" onClick={deleteSelected}>
              Delete
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
