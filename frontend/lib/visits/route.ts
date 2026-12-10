import { distanceM, type LatLng } from "./geo";

/**
 * Visit order: shortest-first from where the rep is (or the first stop), then
 * untangled with 2-opt. Stops without coordinates keep their place at the end.
 * Good enough for a day's 5–25 stops; Google Maps does the actual driving route.
 */
export function optimiseOrder<T extends { point: LatLng | null }>(stops: T[], start?: LatLng | null): T[] {
  const located = stops.filter((s) => s.point);
  const rest = stops.filter((s) => !s.point);
  if (located.length < 3 && !start) return [...located, ...rest];

  // Nearest neighbour.
  const left = [...located];
  const order: T[] = [];
  let here = start ?? left[0].point!;
  if (!start) order.push(left.shift()!);
  while (left.length) {
    let best = 0;
    for (let i = 1; i < left.length; i++) {
      if (distanceM(here, left[i].point!) < distanceM(here, left[best].point!)) best = i;
    }
    const next = left.splice(best, 1)[0];
    order.push(next);
    here = next.point!;
  }

  // 2-opt on the open path: reverse a stretch whenever that shortens it.
  // The start (rep's location, or the first stop) stays first.
  const pts = (start ? [start] : []).concat(order.map((s) => s.point!));
  const items: (T | null)[] = (start ? [null] : ([] as (T | null)[])).concat(order);
  const n = pts.length;
  const dist = (i: number, j: number) => distanceM(pts[i], pts[j]);
  let improved = true;
  for (let round = 0; improved && round < 50; round++) {
    improved = false;
    for (let i = 1; i < n - 1; i++) {
      for (let k = i + 1; k < n; k++) {
        const before = dist(i - 1, i) + (k + 1 < n ? dist(k, k + 1) : 0);
        const after = dist(i - 1, k) + (k + 1 < n ? dist(i, k + 1) : 0);
        if (after + 0.5 < before) {
          pts.splice(i, k - i + 1, ...pts.slice(i, k + 1).reverse());
          items.splice(i, k - i + 1, ...items.slice(i, k + 1).reverse());
          improved = true;
        }
      }
    }
  }
  const best = items.filter((x): x is T => x !== null);
  return [...best, ...rest];
}

export interface RouteStop {
  point: LatLng | null;
  label: string; // name and address, used when there are no coordinates
}

export interface RouteLeg {
  from: number; // 1-based stop numbers
  to: number;
  url: string;
}

const PER_LEG = 10; // Google Maps takes a destination plus at most 9 waypoints.

function place(s: RouteStop) {
  return s.point ? `${s.point.lat},${s.point.lng}` : s.label;
}

/**
 * Google Maps directions links for the stops in order. The first leg starts
 * from the phone's location; each later leg starts at the previous leg's end.
 */
export function routeLegs(stops: RouteStop[]): RouteLeg[] {
  const legs: RouteLeg[] = [];
  for (let i = 0; i < stops.length; i += PER_LEG) {
    const chunk = stops.slice(i, i + PER_LEG);
    const params = new URLSearchParams({ api: "1", travelmode: "driving" });
    if (i > 0) params.set("origin", place(stops[i - 1]));
    params.set("destination", place(chunk[chunk.length - 1]));
    const waypoints = chunk.slice(0, -1).map(place);
    if (waypoints.length) params.set("waypoints", waypoints.join("|"));
    legs.push({ from: i + 1, to: i + chunk.length, url: `https://www.google.com/maps/dir/?${params.toString()}` });
  }
  return legs;
}
