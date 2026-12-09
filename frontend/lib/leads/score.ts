import type { LeadShop } from "./types";

export interface ScoreFactor {
  label: string;
  /** true = a reason this business may need help (raises the score). */
  opportunity: boolean;
}

/** Plain facts behind the heat score, from the data we hold about the shop. */
export function scoreFactors(shop: LeadShop | null): ScoreFactor[] {
  if (!shop) return [];
  const out: ScoreFactor[] = [
    shop.website ? { label: "Has a website", opportunity: false } : { label: "No website", opportunity: true },
  ];
  if (shop.rating != null && shop.rating > 0) {
    out.push(
      shop.rating < 4
        ? { label: `Rating ${shop.rating} (below 4)`, opportunity: true }
        : { label: `Rating ${shop.rating}`, opportunity: false }
    );
  } else {
    out.push({ label: "No rating yet", opportunity: true });
  }
  out.push({ label: `${shop.review_count ?? 0} reviews`, opportunity: false });
  out.push({ label: shop.phone ? "Has a phone number" : "No phone number", opportunity: false });
  return out;
}
