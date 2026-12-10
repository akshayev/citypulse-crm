"use client";

export const dynamic = "force-dynamic";

import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import Link from "next/link";
import { ScrollText, Shuffle, UserPlus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { Spinner } from "@/components/ui/spinner";
import { InviteDialog } from "@/components/team/invite-dialog";
import { DeactivateDialog, EditMemberDialog, RoleDialog } from "@/components/team/member-dialogs";
import { ShareLinkDialog } from "@/components/team/share-link-dialog";
import { TeamTable, type MemberAction } from "@/components/team/team-table";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { autoAssignPool } from "@/lib/leads/mutations";
import { copyInviteLink, reactivateMember } from "@/lib/team/actions";
import { displayName, useTeamAdmin, type TeamMember } from "@/lib/team/data";

/** Admin: invite people, set what they cover, change roles, deactivate. */
export default function UsersPage() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const { user, loading } = useCurrentUser();
  const isAdmin = user?.role === "admin";
  const { data: members = [], isLoading, isError } = useTeamAdmin(isAdmin);

  const [inviting, setInviting] = useState(false);
  const [editing, setEditing] = useState<TeamMember | null>(null);
  const [roleFor, setRoleFor] = useState<TeamMember | null>(null);
  const [deactivating, setDeactivating] = useState<TeamMember | null>(null);
  const [link, setLink] = useState<{ link: string; name: string } | null>(null);
  const [handingOut, setHandingOut] = useState(false);

  useEffect(() => {
    if (!loading && !isAdmin) router.replace("/dashboard");
  }, [loading, isAdmin, router]);

  async function onAction(action: MemberAction, m: TeamMember) {
    const name = displayName(m, m.email);
    if (action === "edit") setEditing(m);
    else if (action === "role") setRoleFor(m);
    else if (action === "deactivate") setDeactivating(m);
    else if (action === "link") {
      try {
        const res = await copyInviteLink(m.id);
        setLink({ link: res.link, name });
      } catch (e) {
        toast.error(e instanceof Error ? e.message : "Couldn't make a link.");
      }
    } else if (action === "reactivate") {
      try {
        await reactivateMember(m.id);
        queryClient.invalidateQueries({ queryKey: ["team"] });
        toast.success(`${name} can sign in again.`);
      } catch (e) {
        toast.error(e instanceof Error ? e.message : "Couldn't reactivate.");
      }
    }
  }

  async function handOut() {
    setHandingOut(true);
    try {
      const n = await autoAssignPool();
      queryClient.invalidateQueries({ queryKey: ["team"] });
      queryClient.invalidateQueries({ queryKey: ["leads"] });
      toast.success(
        n ? `Handed out ${n} lead${n === 1 ? "" : "s"}.` : "Nothing to hand out: no unassigned New leads in the cities reps cover, or everyone is at their daily limit."
      );
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't hand out leads.");
    } finally {
      setHandingOut(false);
    }
  }

  if (loading || !isAdmin) return <Skeleton className="h-40 w-full max-w-5xl" />;

  const reps = members.filter((m) => m.active && m.role === "sales_rep");
  const covering = reps.filter((m) => m.cities.length > 0);

  return (
    <div className="mx-auto max-w-6xl animate-fade-in space-y-5">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <p className="max-w-xl text-sm text-muted-foreground">
          New leads go to reps who cover the shop&apos;s city, in turn, up to each rep&apos;s daily limit. The rest stay
          unassigned for anyone to claim.
        </p>
        <div className="flex flex-wrap gap-2">
          <Button variant="outline" onClick={handOut} disabled={handingOut || covering.length === 0}>
            {handingOut ? <Spinner /> : <Shuffle className="size-4" />} Hand out unassigned leads
          </Button>
          <Button asChild variant="ghost">
            <Link href="/dashboard/audit">
              <ScrollText className="size-4" /> Audit log
            </Link>
          </Button>
          <Button onClick={() => setInviting(true)}>
            <UserPlus className="size-4" /> Invite teammate
          </Button>
        </div>
      </div>

      {!isLoading && reps.length > 0 && covering.length === 0 && (
        <Card className="border-info/30 bg-info/5 p-3 text-sm">
          <p>
            No rep has cities yet, so new leads aren&apos;t handed out automatically. Use{" "}
            <span className="font-medium">Edit cities and limit</span> on a rep to start.
          </p>
        </Card>
      )}

      {isLoading ? (
        <div className="space-y-2">
          {[0, 1, 2].map((i) => (
            <Skeleton key={i} className="h-14 w-full" />
          ))}
        </div>
      ) : isError ? (
        <p className="text-sm text-muted-foreground">Couldn&apos;t load the team. Refresh to try again.</p>
      ) : (
        <TeamTable members={members} meId={user?.id} onAction={onAction} />
      )}

      <InviteDialog open={inviting} onOpenChange={setInviting} />
      <EditMemberDialog member={editing} onClose={() => setEditing(null)} />
      <RoleDialog member={roleFor} onClose={() => setRoleFor(null)} />
      <DeactivateDialog member={deactivating} team={members} onClose={() => setDeactivating(null)} />
      <ShareLinkDialog link={link?.link ?? null} name={link?.name ?? ""} onClose={() => setLink(null)} />
    </div>
  );
}
