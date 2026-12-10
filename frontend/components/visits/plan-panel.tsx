"use client";

import { DncChip, useContactGuard } from "@/components/leads/contact-guard";
import Link from "next/link";
import { ArrowDown, ArrowUp, Check, Navigation, Phone, Route, Shuffle, X } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { directionsUrl, telLink } from "@/lib/leads/contact";
import { cn } from "@/lib/utils";
import { planRemove, planReorder, useRefreshVisits, useVisitPlan, type PlanStop } from "@/lib/visits/data";
import { distanceM, formatDistance, type LatLng } from "@/lib/visits/geo";
import { optimiseOrder, routeLegs } from "@/lib/visits/route";
import { CheckInButton } from "./check-in";

function shopLabel(s: PlanStop) {
  const shop = s.lead.cleaned_shops;
  return [shop?.shop_name, shop?.address, shop?.city].filter(Boolean).join(", ");
}

/** Today's visits: numbered stops, best order, route in Google Maps, check in. */
export function PlanPanel({
  me,
  selectedId,
  onSelect,
  className,
}: {
  me: LatLng | null;
  selectedId: string | null;
  onSelect: (id: string) => void;
  className?: string;
}) {
  const { data: plan, isLoading } = useVisitPlan();
  const refresh = useRefreshVisits();
  const stops = plan?.stops ?? [];
  const done = stops.filter((s) => s.visited_at).length;
  // Route the stops still to visit; label legs with their numbers in the list.
  const pending = stops.map((s, i) => ({ s, n: i + 1 })).filter((x) => !x.s.visited_at);
  const legs = routeLegs(pending.map(({ s }) => ({ point: s.point, label: shopLabel(s) })));

  async function save(order: PlanStop[]) {
    try {
      await planReorder(order.map((s) => s.lead.id));
      await refresh();
    } catch (e) {
      toast.error((e as Error).message);
    }
  }

  function move(i: number, by: -1 | 1) {
    const next = [...stops];
    [next[i], next[i + by]] = [next[i + by], next[i]];
    void save(next);
  }

  async function bestOrder() {
    // Visited stops stay first; the rest are ordered from the rep (or the last visit).
    const visited = stops.filter((s) => s.visited_at);
    const left = stops.filter((s) => !s.visited_at);
    const from = me ?? [...visited].reverse().find((s) => s.point)?.point ?? null;
    await save([...visited, ...optimiseOrder(left, from)]);
    toast.success(me ? "Ordered shortest-first from where you are." : "Ordered shortest-first.");
  }

  const { guard, dialog: contactDialog } = useContactGuard();

  async function remove(id: string) {
    try {
      await planRemove(id);
      await refresh();
    } catch (e) {
      toast.error((e as Error).message);
    }
  }

  return (
    <section aria-labelledby="plan-title" className={cn("flex min-h-0 flex-col", className)} data-testid="plan-panel">
      <div className="flex items-baseline justify-between gap-2 px-4 pt-4 pr-12 lg:pr-4">
        <h2 id="plan-title" className="text-base font-semibold">
          Today&apos;s visits
        </h2>
        {stops.length > 0 && (
          <span className="text-sm text-muted-foreground" data-testid="plan-progress">
            {done} of {stops.length} done
          </span>
        )}
      </div>
      {plan && plan.hidden > 0 && (
        <p className="mx-4 mt-2 rounded-md bg-muted px-3 py-2 text-xs text-muted-foreground">
          {plan.hidden === 1 ? "1 stop was" : `${plan.hidden} stops were`} taken by a teammate and removed.
        </p>
      )}

      {isLoading ? (
        <div className="flex justify-center p-8">
          <Spinner className="size-6" />
        </div>
      ) : stops.length === 0 ? (
        <p className="px-4 py-6 text-sm text-muted-foreground">
          No visits planned. Tap a pin on the map, then <span className="font-medium">Add to today&apos;s visits</span>.
        </p>
      ) : (
        <>
          <ol className="min-h-0 flex-1 space-y-2 overflow-y-auto p-4" aria-label="Stops in order">
            {stops.map((s, i) => {
              const shop = s.lead.cleaned_shops;
              const away = me && s.point ? formatDistance(distanceM(me, s.point)) : "";
              return (
                <li
                  key={s.lead.id}
                  data-testid="plan-stop"
                  className={cn(
                    "rounded-lg border bg-card p-3",
                    s.lead.id === selectedId && "border-primary ring-1 ring-primary"
                  )}
                >
                  <div className="flex items-start gap-3">
                    <button
                      type="button"
                      onClick={() => onSelect(s.lead.id)}
                      aria-label={`Show stop ${i + 1} on the map`}
                      className={cn(
                        "flex size-7 shrink-0 items-center justify-center rounded-full text-xs font-semibold text-white",
                        s.visited_at ? "bg-emerald-600" : "bg-primary"
                      )}
                    >
                      {s.visited_at ? <Check className="size-3.5" aria-label="Visited" /> : i + 1}
                    </button>
                    <div className="min-w-0 flex-1">
                      <Link
                        href={`/dashboard/leads/${s.lead.id}`}
                        className="block truncate text-sm font-medium text-foreground no-underline hover:underline"
                      >
                        {shop?.shop_name ?? "Lead"}
                      </Link>
                      <p className="truncate text-xs text-muted-foreground">
                        {[shop?.city, s.visited_at ? "Visited" : away && `${away} away`].filter(Boolean).join(" · ")}
                      </p>
                    </div>
                    <div className="flex shrink-0 items-center">
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-8"
                        disabled={i === 0}
                        onClick={() => move(i, -1)}
                        aria-label={`Move ${shop?.shop_name ?? "stop"} earlier`}
                      >
                        <ArrowUp className="size-4" />
                      </Button>
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-8"
                        disabled={i === stops.length - 1}
                        onClick={() => move(i, 1)}
                        aria-label={`Move ${shop?.shop_name ?? "stop"} later`}
                      >
                        <ArrowDown className="size-4" />
                      </Button>
                      <Button
                        variant="ghost"
                        size="icon"
                        className="size-8"
                        onClick={() => void remove(s.lead.id)}
                        aria-label={`Remove ${shop?.shop_name ?? "stop"} from today's visits`}
                      >
                        <X className="size-4" />
                      </Button>
                    </div>
                  </div>
                  <div className="mt-2 flex flex-wrap gap-2 pl-10">
                    <CheckInButton lead={s.lead} visited={!!s.visited_at} />
                    {shop && (
                      <Button asChild size="sm" variant="outline">
                        <a
                          href={directionsUrl(shop)}
                          target="_blank"
                          rel="noopener noreferrer"
                          aria-label={`Directions to ${shop.shop_name}`}
                        >
                          <Route className="size-3.5" />
                        </a>
                      </Button>
                    )}
                    {s.lead.dnc ? (
                      <DncChip />
                    ) : shop?.phone ? (
                      <Button asChild size="sm" variant="outline">
                        <a
                          href={telLink(shop.phone)}
                          aria-label={`Call ${shop.shop_name}`}
                          onClick={(e) =>
                            guard({
                              event: e,
                              name: shop.shop_name || "this business",
                              attempts: s.lead.recent_attempts,
                              dnc: s.lead.dnc,
                              href: telLink(shop.phone!),
                            })
                          }
                        >
                          <Phone className="size-3.5" />
                        </a>
                      </Button>
                    ) : null}
                  </div>
                </li>
              );
            })}
          </ol>
          <div className="space-y-2 border-t p-4">
            {stops.length - done >= 2 && (
              <Button variant="outline" className="w-full" onClick={() => void bestOrder()}>
                <Shuffle className="size-4" /> Best order {me ? "from here" : ""}
              </Button>
            )}
            {legs.map((leg) => (
              <Button asChild key={leg.from} className="w-full" data-testid="route-link">
                <a href={leg.url} target="_blank" rel="noopener noreferrer">
                  <Navigation className="size-4" />
                  {legs.length === 1
                    ? "Start route in Google Maps"
                    : `Route: stops ${pending[leg.from - 1].n}–${pending[leg.to - 1].n}`}
                </a>
              </Button>
            ))}
          </div>
        </>
      )}
      {contactDialog}
    </section>
  );
}
