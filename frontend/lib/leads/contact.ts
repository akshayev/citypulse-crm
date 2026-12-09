/** Links for reaching a business: phone, WhatsApp, directions. */

/** `91XXXXXXXXXX` for an Indian mobile number, else null (landlines can't get WhatsApp). */
export function waNumber(phone: string | null | undefined): string | null {
  if (!phone) return null;
  let d = phone.replace(/\D/g, "");
  if (d.length === 12 && d.startsWith("91")) d = d.slice(2);
  else if (d.length === 11 && d.startsWith("0")) d = d.slice(1);
  return d.length === 10 && /^[6-9]/.test(d) ? `91${d}` : null;
}

export function waLink(phone: string | null | undefined, text?: string): string | null {
  const n = waNumber(phone);
  if (!n) return null;
  return `https://wa.me/${n}${text ? `?text=${encodeURIComponent(text)}` : ""}`;
}

export function telLink(phone: string) {
  return `tel:${phone.replace(/[^\d+]/g, "")}`;
}

export function directionsUrl(shop: {
  lat_lng?: string | null;
  shop_name?: string | null;
  address?: string | null;
  city?: string | null;
}) {
  const point = shop.lat_lng?.match(/^\(\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)$/);
  const dest = point
    ? `${point[1]},${point[2]}`
    : [shop.shop_name, shop.address, shop.city].filter(Boolean).join(", ");
  return `https://www.google.com/maps/dir/?api=1&destination=${encodeURIComponent(dest)}`;
}
