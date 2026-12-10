"use client";

export const dynamic = "force-dynamic";

import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { format } from "date-fns";
import { ScrollText } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { AUDIT_ACTIONS, AUDIT_PAGE, describeAudit, useAuditLog } from "@/lib/compliance";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { useRole } from "@/lib/hooks/use-role";
import { useTeamOptions } from "@/lib/team/data";

const field =
  "h-9 rounded-md border border-input bg-background px-2 text-sm shadow-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

/** Admin: who exported, blocked, erased, changed roles or settings, and when. */
export default function AuditPage() {
  const router = useRouter();
  const { isAdmin, loading } = useRole();
  const { user: me } = useCurrentUser();
  const team = useTeamOptions(me?.id, isAdmin);
  const names = new Map(team.map((t) => [t.id, t.isMe ? "You" : t.label]));
  const [action, setAction] = useState("");
  const [actor, setActor] = useState("");
  const [page, setPage] = useState(0);
  const { data, isLoading, isError, refetch, isFetching } = useAuditLog({ action, actor }, page);
  const rows = data?.rows ?? [];
  const total = data?.total ?? 0;

  useEffect(() => {
    if (!loading && !isAdmin) router.replace("/dashboard");
  }, [loading, isAdmin, router]);

  if (loading || !isAdmin) return <Skeleton className="h-40 w-full max-w-4xl" />;

  const who = (id: string | null) => (id ? names.get(id) ?? "A former teammate" : "CityPulse (automatic)");

  return (
    <div className="mx-auto max-w-4xl animate-fade-in space-y-4">
      <p className="text-sm text-muted-foreground">
        A permanent record of exports, do-not-contact changes, erased businesses, team changes, settings and data
        clean-ups. Nobody can edit or delete it.
      </p>

      <div className="flex flex-wrap gap-3" data-testid="audit-filters">
        <div className="space-y-1">
          <label htmlFor="audit-action" className="text-xs text-muted-foreground">
            What
          </label>
          <select
            id="audit-action"
            className={`${field} block`}
            value={action}
            onChange={(e) => {
              setAction(e.target.value);
              setPage(0);
            }}
          >
            <option value="">Everything</option>
            {AUDIT_ACTIONS.map((a) => (
              <option key={a.id} value={a.id}>
                {a.label}
              </option>
            ))}
          </select>
        </div>
        <div className="space-y-1">
          <label htmlFor="audit-actor" className="text-xs text-muted-foreground">
            Who
          </label>
          <select
            id="audit-actor"
            className={`${field} block`}
            value={actor}
            onChange={(e) => {
              setActor(e.target.value);
              setPage(0);
            }}
          >
            <option value="">Anyone</option>
            {team.map((t) => (
              <option key={t.id} value={t.id}>
                {t.isMe ? "You" : t.label}
              </option>
            ))}
            <option value="system">CityPulse (automatic)</option>
          </select>
        </div>
      </div>

      <Card className="gap-0 p-0">
        {isLoading ? (
          <div className="space-y-3 p-4">
            {[0, 1, 2, 3].map((i) => (
              <Skeleton key={i} className="h-10 w-full" />
            ))}
          </div>
        ) : isError ? (
          <div className="p-8 text-center text-sm text-muted-foreground">
            <p>Couldn&apos;t load the audit log.</p>
            <Button variant="outline" size="sm" className="mt-3" onClick={() => refetch()}>
              Retry
            </Button>
          </div>
        ) : rows.length === 0 ? (
          <div className="flex flex-col items-center gap-2 p-10 text-center text-sm text-muted-foreground">
            <ScrollText className="size-6" aria-hidden />
            <p>Nothing recorded{action || actor ? " for these filters" : " yet"}.</p>
          </div>
        ) : (
          <ul className={`divide-y ${isFetching ? "opacity-70" : ""}`} data-testid="audit-list">
            {rows.map((e) => (
              <li key={e.id} className="flex flex-col gap-0.5 px-4 py-3 sm:flex-row sm:items-baseline sm:gap-4" data-testid="audit-row" data-action={e.action}>
                <time
                  dateTime={e.at}
                  className="shrink-0 text-xs tabular-nums text-muted-foreground sm:w-36"
                  title={format(new Date(e.at), "d MMM yyyy, h:mm:ss a")}
                >
                  {format(new Date(e.at), "d MMM yyyy, h:mm a")}
                </time>
                <p className="min-w-0 text-sm">
                  <span className="font-medium">{who(e.actor)}</span> {describeAudit(e, names)}
                </p>
              </li>
            ))}
          </ul>
        )}
        {total > AUDIT_PAGE && (
          <div className="flex items-center justify-between border-t px-4 py-3 text-sm text-muted-foreground">
            <span>
              {page * AUDIT_PAGE + 1}–{Math.min(total, (page + 1) * AUDIT_PAGE)} of {total.toLocaleString("en-IN")}
            </span>
            <div className="flex gap-2">
              <Button variant="outline" size="sm" disabled={page === 0} onClick={() => setPage((p) => p - 1)}>
                Newer
              </Button>
              <Button
                variant="outline"
                size="sm"
                disabled={(page + 1) * AUDIT_PAGE >= total}
                onClick={() => setPage((p) => p + 1)}
              >
                Older
              </Button>
            </div>
          </div>
        )}
      </Card>
    </div>
  );
}
