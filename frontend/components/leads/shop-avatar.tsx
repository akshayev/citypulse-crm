"use client";

import { useState } from "react";
import { cn } from "@/lib/utils";

/**
 * Business photo from Google Maps (the thumbnail SerpApi returned), falling
 * back to SerpApi's cached copy and finally to coloured initials. Google's
 * URLs can expire or be blocked, so every step fails over quietly.
 *
 * A plain <img> on purpose: next/image would need remotePatterns for Google's
 * rotating hosts and would spend the Vercel image-optimisation quota.
 */

const PALETTE = [
  "bg-sky-100 text-sky-800 dark:bg-sky-500/20 dark:text-sky-300",
  "bg-emerald-100 text-emerald-800 dark:bg-emerald-500/20 dark:text-emerald-300",
  "bg-amber-100 text-amber-800 dark:bg-amber-500/20 dark:text-amber-300",
  "bg-violet-100 text-violet-800 dark:bg-violet-500/20 dark:text-violet-300",
  "bg-rose-100 text-rose-800 dark:bg-rose-500/20 dark:text-rose-300",
  "bg-teal-100 text-teal-800 dark:bg-teal-500/20 dark:text-teal-300",
];

function initials(name: string) {
  const words = name.replace(/[^\p{L}\p{N}\s]/gu, "").split(/\s+/).filter(Boolean);
  return ((words[0]?.[0] ?? "?") + (words[1]?.[0] ?? "")).toUpperCase();
}

function colourFor(key: string) {
  let h = 0;
  for (let i = 0; i < key.length; i++) h = (h * 31 + key.charCodeAt(i)) >>> 0;
  return PALETTE[h % PALETTE.length];
}

interface ShopAvatarProps {
  name: string;
  thumbnailUrl?: string | null;
  serpapiThumbnail?: string | null;
  /** Colour key for the initials fallback (the niche keeps a niche one colour). */
  colorKey?: string | null;
  className?: string;
  /** Wide banner (lead details) instead of a square thumbnail. */
  variant?: "square" | "banner";
}

export function ShopAvatar({
  name,
  thumbnailUrl,
  serpapiThumbnail,
  colorKey,
  className,
  variant = "square",
}: ShopAvatarProps) {
  const sources = [thumbnailUrl, serpapiThumbnail].filter(
    (u): u is string => !!u && /^https?:\/\//i.test(u)
  );
  const [failed, setFailed] = useState(0);
  const src = sources[failed];

  if (!src) {
    return (
      <div
        role="img"
        aria-label={name}
        data-testid="shop-avatar-fallback"
        className={cn(
          "flex items-center justify-center font-semibold select-none shrink-0",
          variant === "banner" ? "text-3xl" : "text-sm",
          colourFor(colorKey || name),
          className
        )}
      >
        {initials(name)}
      </div>
    );
  }

  return (
    // eslint-disable-next-line @next/next/no-img-element
    <img
      key={src}
      src={src}
      alt={name}
      loading="lazy"
      decoding="async"
      referrerPolicy="no-referrer"
      draggable={false}
      onError={() => setFailed((f) => f + 1)}
      data-testid="shop-avatar-img"
      className={cn("object-cover shrink-0 bg-muted/50", className)}
    />
  );
}

/** "Open in Google Maps" link for a business (cid is the most precise). */
export function googleMapsUrl(shop: {
  data_cid?: string | null;
  place_id?: string | null;
  shop_name?: string | null;
  address?: string | null;
}) {
  if (shop.data_cid) return `https://maps.google.com/?cid=${encodeURIComponent(shop.data_cid)}`;
  const q = [shop.shop_name, shop.address].filter(Boolean).join(", ");
  const pid = shop.place_id && !shop.place_id.startsWith("sel_") ? shop.place_id : null;
  return `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(q || "business")}${
    pid ? `&query_place_id=${encodeURIComponent(pid)}` : ""
  }`;
}
