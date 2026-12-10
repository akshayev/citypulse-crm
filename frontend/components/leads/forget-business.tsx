"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Eraser } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import { Textarea } from "@/components/ui/textarea";
import { forgetBusiness } from "@/lib/compliance";

/**
 * Admin: erase a business on request. The lead, its history and the business
 * details go; its phone, website and Google listing stay on Do-Not-Contact so
 * it is never scraped or contacted again.
 */
export function ForgetBusiness({ leadId, name }: { leadId: string; name: string }) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const [typed, setTyped] = useState("");
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const matches = typed.trim().toLowerCase() === name.trim().toLowerCase();

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!matches || reason.trim().length < 3) return;
    setBusy(true);
    setError(null);
    try {
      await forgetBusiness(leadId, reason.trim());
      toast.success(`${name} was erased and added to Do-Not-Contact.`);
      await queryClient.invalidateQueries({ queryKey: ["leads"] });
      router.replace("/dashboard/leads");
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't erase this business.");
      setBusy(false);
    }
  }

  return (
    <>
      <Button variant="ghost" size="sm" className="text-muted-foreground hover:text-destructive" onClick={() => setOpen(true)}>
        <Eraser className="size-3.5" /> Forget this business
      </Button>
      <Dialog open={open} onOpenChange={(o) => !busy && setOpen(o)}>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>Forget {name}?</DialogTitle>
            <DialogDescription>
              For a business that asked to be removed. The lead, its notes and history, and the business details are
              deleted for good. Its phone, website and Google listing stay on the Do-Not-Contact list so it never comes
              back. This is recorded in the audit log.
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={submit} className="space-y-4">
            <div className="space-y-1.5">
              <Label htmlFor="forget-reason">Why</Label>
              <Textarea
                id="forget-reason"
                value={reason}
                onChange={(e) => setReason(e.target.value)}
                placeholder="e.g. Owner emailed on 12 Dec asking to be removed"
                maxLength={300}
                rows={2}
              />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="forget-name">Type the business name to confirm</Label>
              <Input id="forget-name" value={typed} onChange={(e) => setTyped(e.target.value)} autoComplete="off" placeholder={name} />
            </div>
            {error && (
              <p role="alert" className="rounded-lg border border-destructive/50 p-3 text-sm font-medium text-destructive">
                {error}
              </p>
            )}
            <DialogFooter>
              <Button type="button" variant="outline" onClick={() => setOpen(false)} disabled={busy}>
                Cancel
              </Button>
              <Button type="submit" variant="destructive" disabled={!matches || reason.trim().length < 3 || busy}>
                {busy && <Spinner />} Erase for good
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </>
  );
}
