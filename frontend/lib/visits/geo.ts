/** Coordinates and distances for the map and visit plans. */

export interface LatLng {
  lat: number;
  lng: number;
}

/** A shop's stored point, as Postgres prints it: "(lat,lng)". */
export function parseLatLng(text: string | null | undefined): LatLng | null {
  const m = text?.match(/^\(\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)$/);
  if (!m) return null;
  const lat = Number(m[1]);
  const lng = Number(m[2]);
  return Number.isFinite(lat) && Number.isFinite(lng) ? { lat, lng } : null;
}

/** Great-circle distance in metres. */
export function distanceM(a: LatLng, b: LatLng) {
  const rad = (d: number) => (d * Math.PI) / 180;
  const h =
    Math.sin(rad(b.lat - a.lat) / 2) ** 2 +
    Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(rad(b.lng - a.lng) / 2) ** 2;
  return 2 * 6371000 * Math.asin(Math.sqrt(h));
}

/** "40 m", "850 m", "2.3 km", "18 km". */
export function formatDistance(m: number | null | undefined) {
  if (m == null || !Number.isFinite(m)) return "";
  if (m < 1000) return `${Math.max(10, Math.round(m / 10) * 10)} m`;
  return m < 10000 ? `${(m / 1000).toFixed(1)} km` : `${Math.round(m / 1000)} km`;
}
