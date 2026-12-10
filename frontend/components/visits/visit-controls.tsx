"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { Check, MapPinPlus } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import type { Lead } from "@/lib/leads/types";
import { planAdd, planRemove, useRefreshVisits, useVisitPlan } from "@/lib/visits/data";
import { CheckInButton } from "./check-in";

/** Lead page: check in at the shop, and add it to (or take it off) today's visits. */
export function VisitControls({ lead }: { lead: Lead }) {
  const { user } = useCurrentUser();
  const router = useRouter();
  const { data: plan } = useVisitPlan();
  const refresh = useRefreshVisits();
  const stop = plan?.stops.find((s) => s.lead.id === lead.id);
  const canWork = user?.role === "admin" || lead.owner !== "teammate";
  if (!canWork || lead.status === "won" || lead.status === "lost") return null;

  async function toggle() {
    try {
      if (stop) {
        await planRemove(lead.id);
        toast.success("Removed from today's visits.");
      } else {
        await planAdd([lead.id]);
        toast.success("Added to today's visits.", {
          action: { label: "See plan", onClick: () => router.push("/dashboard/map?plan=1") },
        });
      }
      await refresh();
    } catch (e) {
      toast.error((e as Error).message);
    }
  }

  return (
    <div className="flex flex-wrap items-center gap-2" data-testid="visit-controls">
      <span className="text-sm text-muted-foreground">Visit</span>
      <CheckInButton lead={lead} variant="outline" />
      <Button size="sm" variant={stop ? "secondary" : "outline"} onClick={() => void toggle()}>
        {stop ? <Check className="size-3.5" /> : <MapPinPlus className="size-3.5" />}
        {stop ? (stop.visited_at ? "Visited today" : "In today's visits") : "Add to today's visits"}
      </Button>
      {stop && (
        <Link href="/dashboard/map?plan=1" className="text-sm text-primary underline-offset-2 hover:underline">
          See plan
        </Link>
      )}
    </div>
  );
}
