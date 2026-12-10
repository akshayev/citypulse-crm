"use client";

export const dynamic = "force-dynamic";

import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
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
import { PushSettings } from "@/components/settings/push-settings";
import { ThemeSegmented } from "@/components/shell/theme-toggle";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import { useRole } from "@/lib/hooks/use-role";
import { toast } from "sonner";
import { format } from "date-fns";
import Link from "next/link";
import { Shield, Trash2, Ban, Lock, Palette } from "lucide-react";

interface DNCRecord {
  id: string;
  phone: string | null;
  website_domain: string | null;
  place_id: string | null;
  shop_name: string | null;
  reason: string;
  blocked_at: string;
}

export default function SettingsPage() {
  const queryClient = useQueryClient();
  const { isAdmin } = useRole();
  const [removing, setRemoving] = useState<DNCRecord | null>(null);

  const { data: dncList = [], isLoading, isError, refetch } = useQuery<DNCRecord[]>({
    queryKey: ["dnc_registry"],
    queryFn: async () => {
      const supabase = createClient();
      const { data, error } = await supabase
        .from("dnc_registry")
        .select("*")
        .order("blocked_at", { ascending: false });

      if (error) throw error;
      return data as DNCRecord[];
    },
  });

  const deleteDNC = useMutation({
    mutationFn: async (id: string) => {
      const supabase = createClient();
      const { data, error } = await supabase
        .from("dnc_registry")
        .delete()
        .eq("id", id)
        .select("id");
      if (error) throw error;
      // RLS silently deletes 0 rows for non-admins: don't report success then.
      if (!data || data.length === 0) {
        throw new Error("Only admins can remove DNC entries.");
      }
    },
    onSuccess: () => {
      toast.success("Removed from DNC list.");
      queryClient.invalidateQueries({ queryKey: ["dnc_registry"] });
    },
    onError: (err) => {
      toast.error(err.message || "Failed to remove DNC entry. You might not have admin rights.");
    },
  });

  return (
    <div className="mx-auto max-w-4xl animate-fade-in space-y-6">
      <p className="text-sm text-muted-foreground">Manage your account and CRM preferences.</p>

      <PushSettings />

      <Card className="gap-3 p-5">
        <div className="flex items-center gap-2">
          <Palette className="size-5 text-primary" />
          <h2 className="text-base font-semibold">Appearance</h2>
        </div>
        <p className="text-sm text-muted-foreground">Choose light, dark, or follow your device.</p>
        <ThemeSegmented />
      </Card>

      <Card className="gap-3 p-5">
        <div className="flex items-center gap-2">
          <Lock className="size-5 text-primary" />
          <h2 className="text-base font-semibold">Password</h2>
        </div>
        <p className="text-sm text-muted-foreground">Change the password you use to sign in to CityPulse.</p>
        <div>
          <Button asChild variant="secondary" size="sm">
            <Link href="/dashboard/account#change-password">
              <Lock className="size-4" />
              Change password
            </Link>
          </Button>
        </div>
      </Card>

      <Card className="gap-3 p-5">
        <div className="flex items-center gap-2">
          <Shield className="size-5 text-primary" />
          <h2 className="text-base font-semibold">Do-not-contact list</h2>
        </div>
        <p className="text-sm text-muted-foreground">
          Businesses listed here are blocked from future scrapes and outreach.
        </p>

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
        ) : dncList.length === 0 ? (
          <div className="rounded-lg border border-dashed p-8 text-center text-sm text-muted-foreground">
            <Ban className="mx-auto mb-2 size-8 opacity-50" />
            <p>Nobody is on the list yet. Rejected leads show up here.</p>
          </div>
        ) : (
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Business / contact</TableHead>
                <TableHead>Reason</TableHead>
                <TableHead>Blocked</TableHead>
                {isAdmin && <TableHead className="text-right">Remove</TableHead>}
              </TableRow>
            </TableHeader>
            <TableBody>
              {dncList.map((record) => (
                <TableRow key={record.id}>
                  <TableCell>
                    <div className="font-medium">
                      {record.shop_name || record.website_domain || record.phone || "N/A"}
                    </div>
                    <div className="text-xs text-muted-foreground">
                      {record.phone && record.website_domain
                        ? `${record.phone} · ${record.website_domain}`
                        : record.shop_name
                          ? record.website_domain || record.phone || "Google Maps listing"
                          : record.website_domain
                            ? record.phone || "N/A"
                            : "N/A"}
                    </div>
                  </TableCell>
                  <TableCell className="whitespace-normal text-muted-foreground">{record.reason}</TableCell>
                  <TableCell className="text-muted-foreground">
                    {format(new Date(record.blocked_at), "MMM d, yyyy")}
                  </TableCell>
                  {isAdmin && (
                    <TableCell className="text-right">
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-8 text-muted-foreground hover:text-destructive"
                        onClick={() => setRemoving(record)}
                        disabled={deleteDNC.isPending}
                        aria-label="Remove from DNC"
                        title="Remove from DNC"
                      >
                        <Trash2 className="size-4" />
                      </Button>
                    </TableCell>
                  )}
                </TableRow>
              ))}
            </TableBody>
          </Table>
        )}
      </Card>

      <AlertDialog open={!!removing} onOpenChange={(o) => !o && setRemoving(null)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Remove from do-not-contact list?</AlertDialogTitle>
            <AlertDialogDescription>
              {removing?.shop_name || removing?.website_domain || removing?.phone || "This business"} can be scraped and
              contacted again.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Keep blocked</AlertDialogCancel>
            <AlertDialogAction
              onClick={() => {
                if (removing) deleteDNC.mutate(removing.id);
              }}
            >
              Remove
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}
