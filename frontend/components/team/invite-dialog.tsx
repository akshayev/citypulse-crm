"use client";

import { useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import type { Role } from "@/lib/hooks/use-current-user";
import { inviteMember } from "@/lib/team/actions";
import { CitiesInput } from "./cities-input";
import { ShareLinkDialog } from "./share-link-dialog";

const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const selectClass =
  "h-9 w-full rounded-md border border-input bg-background px-3 text-sm outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

export function InviteDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (o: boolean) => void }) {
  const queryClient = useQueryClient();
  const [name, setName] = useState("");
  const [email, setEmail] = useState("");
  const [role, setRole] = useState<Role>("sales_rep");
  const [cities, setCities] = useState<string[]>([]);
  const [cap, setCap] = useState("20");
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [shared, setShared] = useState<{ link: string; name: string } | null>(null);

  function reset() {
    setName("");
    setEmail("");
    setRole("sales_rep");
    setCities([]);
    setCap("20");
    setError(null);
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    const capN = Number(cap);
    if (!name.trim()) return setError("Enter their name.");
    if (!EMAIL_RE.test(email.trim())) return setError("Enter a valid email address.");
    if (!Number.isInteger(capN) || capN < 0 || capN > 200) return setError("Daily limit must be 0 to 200.");
    setError(null);
    setSaving(true);
    try {
      const res = await inviteMember({ email: email.trim(), full_name: name.trim(), role, cities, daily_cap: capN });
      queryClient.invalidateQueries({ queryKey: ["team"] });
      onOpenChange(false);
      if (res.email_sent) {
        toast.success(`Invite sent to ${email.trim()}.`);
      } else if (res.link) {
        setShared({ link: res.link, name: name.trim() });
      }
      reset();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't send the invite.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <>
      <Dialog
        open={open}
        onOpenChange={(o) => {
          if (!o) setError(null);
          onOpenChange(o);
        }}
      >
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>Invite a teammate</DialogTitle>
            <DialogDescription>They get an email with a link to choose a password.</DialogDescription>
          </DialogHeader>
          <form onSubmit={submit} className="space-y-4" noValidate>
            {error && (
              <p role="alert" className="rounded-lg border border-destructive/20 bg-destructive/10 p-3 text-sm text-destructive">
                {error}
              </p>
            )}
            <div className="space-y-1.5">
              <Label htmlFor="invite-name">Name</Label>
              <Input id="invite-name" value={name} onChange={(e) => setName(e.target.value)} maxLength={120} autoComplete="off" />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="invite-email">Email</Label>
              <Input
                id="invite-email"
                type="email"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                autoComplete="off"
                inputMode="email"
              />
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-1.5">
                <Label htmlFor="invite-role">Role</Label>
                <select id="invite-role" className={selectClass} value={role} onChange={(e) => setRole(e.target.value as Role)}>
                  <option value="sales_rep">Sales rep</option>
                  <option value="admin">Admin</option>
                </select>
              </div>
              <div className="space-y-1.5">
                <Label htmlFor="invite-cap">New leads per day</Label>
                <Input
                  id="invite-cap"
                  type="number"
                  min={0}
                  max={200}
                  value={cap}
                  onChange={(e) => setCap(e.target.value)}
                  disabled={role === "admin"}
                />
              </div>
            </div>
            {role === "sales_rep" ? (
              <div className="space-y-1.5">
                <Label htmlFor="invite-cities">Cities they cover</Label>
                <CitiesInput id="invite-cities" value={cities} onChange={setCities} />
              </div>
            ) : (
              <p className="text-xs text-muted-foreground">
                Admins can do everything, including managing the team. They aren&apos;t given leads automatically.
              </p>
            )}
            <div className="flex justify-end gap-2 pt-1">
              <Button type="button" variant="ghost" onClick={() => onOpenChange(false)}>
                Cancel
              </Button>
              <Button type="submit" disabled={saving}>
                {saving && <Spinner className="text-primary-foreground" />}
                {saving ? "Sending..." : "Send invite"}
              </Button>
            </div>
          </form>
        </DialogContent>
      </Dialog>
      <ShareLinkDialog
        link={shared?.link ?? null}
        name={shared?.name ?? ""}
        reason="The invite email couldn't be sent (email may not be set up yet)."
        onClose={() => setShared(null)}
      />
    </>
  );
}
