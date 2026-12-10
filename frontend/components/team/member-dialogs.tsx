"use client";

import { useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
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
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import { deactivateMember, setMemberRole, updateMember } from "@/lib/team/actions";
import { displayName, type TeamMember } from "@/lib/team/data";
import { CitiesInput } from "./cities-input";

const selectClass =
  "h-9 w-full rounded-md border border-input bg-background px-3 text-sm outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

function useRefreshTeam() {
  const queryClient = useQueryClient();
  return () => {
    queryClient.invalidateQueries({ queryKey: ["team"] });
    queryClient.invalidateQueries({ queryKey: ["leads"] });
  };
}

/** Cities covered and daily auto-assign limit. */
export function EditMemberDialog({ member, onClose }: { member: TeamMember | null; onClose: () => void }) {
  return (
    <Dialog open={!!member} onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-w-md">
        {member && <EditForm key={member.id} member={member} onClose={onClose} />}
      </DialogContent>
    </Dialog>
  );
}

function EditForm({ member, onClose }: { member: TeamMember; onClose: () => void }) {
  const refresh = useRefreshTeam();
  const [cities, setCities] = useState(member.cities);
  const [cap, setCap] = useState(String(member.daily_cap));
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const name = displayName(member, member.email);

  async function save(e: React.FormEvent) {
    e.preventDefault();
    const capN = Number(cap);
    if (!Number.isInteger(capN) || capN < 0 || capN > 200) return setError("Daily limit must be 0 to 200.");
    setSaving(true);
    try {
      await updateMember(member.id, cities, capN);
      refresh();
      toast.success(`Saved ${name}.`);
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't save.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <>
      <DialogHeader>
        <DialogTitle>{name}</DialogTitle>
        <DialogDescription>New leads in these cities go to {name.split(" ")[0]}, up to the daily limit.</DialogDescription>
      </DialogHeader>
      <form onSubmit={save} className="space-y-4" noValidate>
        {error && (
          <p role="alert" className="rounded-lg border border-destructive/20 bg-destructive/10 p-3 text-sm text-destructive">
            {error}
          </p>
        )}
        <div className="space-y-1.5">
          <Label htmlFor="edit-cities">Cities they cover</Label>
          <CitiesInput id="edit-cities" value={cities} onChange={setCities} />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="edit-cap">New leads per day</Label>
          <Input id="edit-cap" type="number" min={0} max={200} value={cap} onChange={(e) => setCap(e.target.value)} className="w-28" />
        </div>
        <div className="flex justify-end gap-2">
          <Button type="button" variant="ghost" onClick={onClose}>
            Cancel
          </Button>
          <Button type="submit" disabled={saving}>
            {saving && <Spinner className="text-primary-foreground" />} Save
          </Button>
        </div>
      </form>
    </>
  );
}

/** Make admin / make rep, with a confirmation. */
export function RoleDialog({ member, onClose }: { member: TeamMember | null; onClose: () => void }) {
  const refresh = useRefreshTeam();
  const [busy, setBusy] = useState(false);
  const toAdmin = member?.role !== "admin";
  const name = member ? displayName(member, member.email) : "";

  async function confirm() {
    if (!member) return;
    setBusy(true);
    try {
      await setMemberRole(member.id, toAdmin ? "admin" : "sales_rep");
      refresh();
      toast.success(toAdmin ? `${name} is now an admin.` : `${name} is now a sales rep.`);
      onClose();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "Couldn't change the role.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <AlertDialog open={!!member} onOpenChange={(o) => !o && onClose()}>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>{toAdmin ? `Make ${name} an admin?` : `Make ${name} a sales rep?`}</AlertDialogTitle>
          <AlertDialogDescription>
            {toAdmin
              ? "Admins see every lead, run scrapes, see costs and manage the team. It takes effect straight away."
              : "They'll only see their own leads and the unassigned pool. It takes effect straight away."}
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel>Cancel</AlertDialogCancel>
          <AlertDialogAction
            onClick={(e) => {
              e.preventDefault();
              void confirm();
            }}
            disabled={busy}
          >
            {busy && <Spinner />} {toAdmin ? "Make admin" : "Make sales rep"}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

/** Deactivate: choose who takes their open leads. */
export function DeactivateDialog({
  member,
  team,
  onClose,
}: {
  member: TeamMember | null;
  team: TeamMember[];
  onClose: () => void;
}) {
  return (
    <Dialog open={!!member} onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-w-md">
        {member && <DeactivateForm key={member.id} member={member} team={team} onClose={onClose} />}
      </DialogContent>
    </Dialog>
  );
}

function DeactivateForm({ member, team, onClose }: { member: TeamMember; team: TeamMember[]; onClose: () => void }) {
  const refresh = useRefreshTeam();
  const [to, setTo] = useState("");
  const [busy, setBusy] = useState(false);
  const name = displayName(member, member.email);
  const others = team.filter((t) => t.active && t.id !== member.id && t.status !== "invited");

  async function confirm() {
    setBusy(true);
    try {
      const { moved } = await deactivateMember(member.id, to || null);
      refresh();
      const target = others.find((t) => t.id === to);
      const who = target ? displayName(target, target.email) : "the pool";
      toast.success(`${name} is deactivated.${moved ? ` ${moved} open lead${moved === 1 ? "" : "s"} moved to ${who}.` : ""}`);
      onClose();
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "Couldn't deactivate.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <DialogHeader>
        <DialogTitle>Deactivate {name}?</DialogTitle>
        <DialogDescription>
          They&apos;re signed out and can&apos;t sign in again until you reactivate them. Their history stays.
        </DialogDescription>
      </DialogHeader>
      <div className="space-y-1.5">
        <Label htmlFor="deactivate-to">
          Their {member.open_leads} open lead{member.open_leads === 1 ? "" : "s"} go to
        </Label>
        <select id="deactivate-to" className={selectClass} value={to} onChange={(e) => setTo(e.target.value)}>
          <option value="">The unassigned pool</option>
          {others.map((t) => (
            <option key={t.id} value={t.id}>
              {displayName(t, t.email)}
            </option>
          ))}
        </select>
        <p className="text-xs text-muted-foreground">Won and lost leads stay under their name.</p>
      </div>
      <div className="flex justify-end gap-2">
        <Button variant="ghost" onClick={onClose}>
          Cancel
        </Button>
        <Button variant="destructive" onClick={confirm} disabled={busy}>
          {busy && <Spinner />} Deactivate
        </Button>
      </div>
    </>
  );
}
