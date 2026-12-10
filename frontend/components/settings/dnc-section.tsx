"use client";

import { useEffect, useState } from "react";
import { format } from "date-fns";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Ban, Plus, Search, Shield, Trash2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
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
import { Skeleton } from "@/components/ui/skeleton";
import { Spinner } from "@/components/ui/spinner";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { DNC_PAGE, addToDnc, removeFromDnc, useDncList, type DncRow } from "@/lib/compliance";

const label = (r: DncRow) => r.shop_name || r.website_domain || r.phone || "Google Maps listing";
const detail = (r: DncRow) =>
  [r.phone, r.website_domain, !r.phone && !r.website_domain && r.place_id ? "Google Maps listing" : null]
    .filter(Boolean)
    .join(" · ");

/** Do-Not-Contact list: anyone can add; only admins remove, with a reason. */
export function DncSection({ isAdmin }: { isAdmin: boolean }) {
  const queryClient = useQueryClient();
  const [input, setInput] = useState("");
  const [search, setSearch] = useState("");
  const [page, setPage] = useState(0);
  const [adding, setAdding] = useState(false);
  const [removing, setRemoving] = useState<DncRow | null>(null);
  const { data, isLoading, isError, refetch, isFetching } = useDncList(search, page);
  const rows = data?.rows ?? [];
  const total = data?.total ?? 0;
  const pages = Math.max(1, Math.ceil(total / DNC_PAGE));

  useEffect(() => {
    const t = setTimeout(() => {
      setSearch(input.trim());
      setPage(0);
    }, 300);
    return () => clearTimeout(t);
  }, [input]);

  const refresh = () => queryClient.invalidateQueries({ queryKey: ["dnc"] });

  return (
    <Card className="gap-3 p-5" data-testid="dnc-section">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <Shield className="size-5 text-primary" />
          <h2 className="text-base font-semibold">Do-not-contact list</h2>
        </div>
        <Button size="sm" variant="secondary" onClick={() => setAdding(true)}>
          <Plus className="size-4" /> Add number or website
        </Button>
      </div>
      <p className="text-sm text-muted-foreground">
        Businesses here are never scraped again and can&apos;t be called or messaged from CityPulse. Choosing “Asked not
        to be contacted” on a lead adds it automatically. Entries stay until an admin removes one, with a reason.
      </p>

      <div className="relative">
        <Search className="pointer-events-none absolute left-2.5 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
        <Input
          aria-label="Search the do-not-contact list"
          placeholder="Search by name, phone or website"
          value={input}
          onChange={(e) => setInput(e.target.value)}
          className="pl-8"
        />
      </div>

      {isLoading ? (
        <div className="space-y-2">
          {[0, 1, 2].map((i) => (
            <Skeleton key={i} className="h-10 w-full" />
          ))}
        </div>
      ) : isError ? (
        <div className="rounded-lg border border-dashed p-8 text-center text-sm text-muted-foreground">
          <p>Couldn&apos;t load the do-not-contact list.</p>
          <Button variant="outline" size="sm" className="mt-3" onClick={() => refetch()}>
            Retry
          </Button>
        </div>
      ) : rows.length === 0 ? (
        <div className="rounded-lg border border-dashed p-8 text-center text-sm text-muted-foreground">
          <Ban className="mx-auto mb-2 size-8 opacity-50" />
          <p>{search ? "Nothing on the list matches that." : "Nobody is on the list yet."}</p>
        </div>
      ) : (
        <div className={isFetching ? "opacity-70 transition-opacity" : "transition-opacity"}>
          <Table data-testid="dnc-table">
            <TableHeader>
              <TableRow>
                <TableHead>Business / contact</TableHead>
                <TableHead className="hidden sm:table-cell">Reason</TableHead>
                <TableHead>Added</TableHead>
                {isAdmin && <TableHead className="text-right">Remove</TableHead>}
              </TableRow>
            </TableHeader>
            <TableBody>
              {rows.map((r) => (
                <TableRow key={r.id}>
                  <TableCell className="whitespace-normal">
                    <div className="font-medium">{label(r)}</div>
                    <div className="text-xs text-muted-foreground">{detail(r)}</div>
                    <div className="text-xs text-muted-foreground sm:hidden">{r.reason}</div>
                  </TableCell>
                  <TableCell className="hidden whitespace-normal text-muted-foreground sm:table-cell">{r.reason}</TableCell>
                  <TableCell className="text-muted-foreground">
                    {format(new Date(r.blocked_at), "d MMM yyyy")}
                    {r.blocked_by_name && <div className="text-xs">by {r.blocked_by_name}</div>}
                  </TableCell>
                  {isAdmin && (
                    <TableCell className="text-right">
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-9 text-muted-foreground hover:text-destructive"
                        onClick={() => setRemoving(r)}
                        aria-label={`Remove ${label(r)} from the do-not-contact list`}
                      >
                        <Trash2 className="size-4" />
                      </Button>
                    </TableCell>
                  )}
                </TableRow>
              ))}
            </TableBody>
          </Table>
          {total > DNC_PAGE && (
            <div className="mt-3 flex items-center justify-between text-sm text-muted-foreground">
              <span>
                {page * DNC_PAGE + 1}–{Math.min(total, (page + 1) * DNC_PAGE)} of {total.toLocaleString("en-IN")}
              </span>
              <div className="flex gap-2">
                <Button variant="outline" size="sm" disabled={page === 0} onClick={() => setPage((p) => p - 1)}>
                  Previous
                </Button>
                <Button variant="outline" size="sm" disabled={page + 1 >= pages} onClick={() => setPage((p) => p + 1)}>
                  Next
                </Button>
              </div>
            </div>
          )}
        </div>
      )}

      {adding && <AddDialog onClose={() => setAdding(false)} onAdded={refresh} />}
      {removing && (
        <RemoveDialog
          key={removing.id}
          row={removing}
          onClose={() => setRemoving(null)}
          onRemoved={() => {
            // Removing the only entry on a later page would leave an empty page with no way back.
            if (rows.length === 1 && page > 0) setPage(page - 1);
            return refresh();
          }}
        />
      )}
    </Card>
  );
}

function AddDialog({ onClose, onAdded }: { onClose: () => void; onAdded: () => Promise<unknown> }) {
  const [phone, setPhone] = useState("");
  const [website, setWebsite] = useState("");
  const [name, setName] = useState("");
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!phone.trim() && !website.trim()) return setError("Enter a phone number or a website.");
    setBusy(true);
    setError(null);
    try {
      const added = await addToDnc({ phone, website, shopName: name, reason });
      await onAdded();
      toast.success(added ? "Added to the do-not-contact list." : "That was already on the list.");
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't add it.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>Add to do-not-contact</DialogTitle>
          <DialogDescription>
            For a business that asked not to be contacted, for example by replying STOP on WhatsApp.
          </DialogDescription>
        </DialogHeader>
        <form onSubmit={submit} className="space-y-4" noValidate>
          <div className="space-y-1.5">
            <Label htmlFor="dnc-phone">Phone</Label>
            <Input id="dnc-phone" type="tel" inputMode="tel" value={phone} onChange={(e) => setPhone(e.target.value)} placeholder="98765 43210" />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="dnc-website">Website (optional)</Label>
            <Input id="dnc-website" value={website} onChange={(e) => setWebsite(e.target.value)} placeholder="example.com" />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="dnc-name">Business name (optional)</Label>
            <Input id="dnc-name" value={name} onChange={(e) => setName(e.target.value)} maxLength={200} />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="dnc-reason">Reason (optional)</Label>
            <Input
              id="dnc-reason"
              value={reason}
              onChange={(e) => setReason(e.target.value)}
              placeholder="Asked not to be contacted"
              maxLength={300}
            />
          </div>
          {error && (
            <p role="alert" className="rounded-lg border border-destructive/50 p-3 text-sm font-medium text-destructive">
              {error}
            </p>
          )}
          <DialogFooter>
            <Button type="button" variant="outline" onClick={onClose}>
              Cancel
            </Button>
            <Button type="submit" disabled={busy}>
              {busy && <Spinner className="text-primary-foreground" />} Add
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

function RemoveDialog({
  row,
  onClose,
  onRemoved,
}: {
  row: DncRow;
  onClose: () => void;
  onRemoved: () => Promise<unknown>;
}) {
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (reason.trim().length < 3) return setError("Say why this entry is being removed.");
    setBusy(true);
    setError(null);
    try {
      await removeFromDnc(row.id, reason.trim());
      await onRemoved();
      toast.success("Removed from the do-not-contact list.");
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Couldn't remove it.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>Remove from do-not-contact?</DialogTitle>
          <DialogDescription>
            {label(row)} can be scraped and contacted again. The removal and your reason are
            recorded in the audit log.
          </DialogDescription>
        </DialogHeader>
        <form onSubmit={submit} className="space-y-4" noValidate>
          <div className="space-y-1.5">
            <Label htmlFor="dnc-remove-reason">Reason</Label>
            <Input
              id="dnc-remove-reason"
              value={reason}
              onChange={(e) => setReason(e.target.value)}
              placeholder="e.g. Added by mistake; the owner asked us to call back"
              maxLength={300}
            />
          </div>
          {error && (
            <p role="alert" className="rounded-lg border border-destructive/50 p-3 text-sm font-medium text-destructive">
              {error}
            </p>
          )}
          <DialogFooter>
            <Button type="button" variant="outline" onClick={onClose}>
              Keep blocked
            </Button>
            <Button type="submit" variant="destructive" disabled={busy}>
              {busy && <Spinner />} Remove
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
