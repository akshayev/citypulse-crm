"use client";

import Link from "next/link";
import { Check, ExternalLink, MapPinPlus, Phone, Route, X } from "lucide-react";
import { toast } from "sonner";
import { DncChip, useContactGuard } from "@/components/leads/contact-guard";
import { HeatChip } from "@/components/leads/heat-chip";
import { ownerText } from "@/components/leads/owner-avatar";
import { StageBadge } from "@/components/leads/stage-badge";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { directionsUrl, telLink } from "@/lib/leads/contact";
import { planAdd, planRemove, useRefreshVisits, type MapLead } from "@/lib/visits/data";
import { distanceM, formatDistance, type LatLng } from "@/lib/visits/geo";

/** The lead behind a tapped pin. */
export function PinCard({ pin, me, onClose }: { pin: MapLead; me: LatLng | null; onClose: () => void }) {
  const refresh = useRefreshVisits();
  const { guard, dialog: contactDialog } = useContactGuard();
  const away = me ? formatDistance(distanceM(me, pin)) : "";

  async function toggle() {
    try {
      if (pin.in_plan_today) {
        await planRemove(pin.id);
        toast.success("Removed from today's visits.");
      } else {
        await planAdd([pin.id]);
        toast.success("Added to today's visits.");
      }
      await refresh();
    } catch (e) {
      toast.error((e as Error).message);
    }
  }

  return (
    <Card className="gap-3 p-4 shadow-lg" data-testid="pin-card" role="region" aria-label={pin.shop_name}>
      <div className="flex items-start gap-2">
        <div className="min-w-0 flex-1">
          <p className="truncate font-semibold">{pin.shop_name}</p>
          <p className="truncate text-xs text-muted-foreground">
            {[pin.niche, pin.city, away && `${away} away`].filter(Boolean).join(" · ")}
          </p>
        </div>
        <Button variant="ghost" size="icon" className="-mr-2 -mt-2 size-8" aria-label="Close" onClick={onClose}>
          <X className="size-4" />
        </Button>
      </div>
      <div className="flex flex-wrap items-center gap-2 text-xs">
        <StageBadge status={pin.status} />
        <HeatChip score={pin.heat_score ?? 0} />
        <span className="text-muted-foreground">{ownerText(pin)}</span>
      </div>
      <div className="grid grid-cols-2 gap-2 sm:flex sm:flex-wrap">
        <Button size="sm" variant={pin.in_plan_today ? "secondary" : "default"} onClick={() => void toggle()}>
          {pin.in_plan_today ? <Check className="size-3.5" /> : <MapPinPlus className="size-3.5" />}
          {pin.in_plan_today ? "In today's visits" : "Add to today's visits"}
        </Button>
        <Button asChild size="sm" variant="outline">
          <a href={directionsUrl({ lat_lng: `(${pin.lat},${pin.lng})` })} target="_blank" rel="noopener noreferrer">
            <Route className="size-3.5" /> Directions
          </a>
        </Button>
        {pin.dnc ? (
          <DncChip />
        ) : pin.phone ? (
          <Button asChild size="sm" variant="outline">
            <a
              href={telLink(pin.phone)}
              onClick={(e) =>
                guard({
                  event: e,
                  name: pin.shop_name,
                  attempts: pin.recent_attempts,
                  dnc: pin.dnc,
                  href: telLink(pin.phone!),
                })
              }
            >
              <Phone className="size-3.5" /> Call
            </a>
          </Button>
        ) : null}
        <Button asChild size="sm" variant="outline">
          <Link href={`/dashboard/leads/${pin.id}`}>
            <ExternalLink className="size-3.5" /> Open lead
          </Link>
        </Button>
      </div>
      {contactDialog}
    </Card>
  );
}
