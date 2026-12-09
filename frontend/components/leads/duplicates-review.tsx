"use client";

import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Copy, Check, X, MapPin, Phone } from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import { formatPhone } from "@/lib/utils";
import { ShopAvatar } from "./shop-avatar";

/**
 * Admin list of "possible duplicates" the scraper held back: a business with a
 * very similar name very close to one already in the CRM, but a different
 * Google id. Keep = it's a different business (added as a lead); Discard = same
 * business (never offered again).
 */

interface RawItem {
  title?: string;
  address?: string;
  phone?: string;
  thumbnail?: string;
  serpapi_thumbnail?: string;
}

interface Candidate {
  id: string;
  place_id: string;
  match_place_id: string | null;
  item: RawItem;
  city: string | null;
  niche: string | null;
  similarity: number | null;
  distance_m: number | null;
  created_at: string;
}

interface MatchShop {
  place_id: string;
  shop_name: string;
  address: string | null;
  phone: string | null;
  niche: string | null;
  thumbnail_url: string | null;
  serpapi_thumbnail: string | null;
}

function Side({
  label,
  name,
  address,
  phone,
  thumb,
  thumb2,
  colorKey,
}: {
  label: string;
  name: string;
  address?: string | null;
  phone?: string | null;
  thumb?: string | null;
  thumb2?: string | null;
  colorKey?: string | null;
}) {
  return (
    <div className="flex gap-3 min-w-0 flex-1">
      <ShopAvatar
        name={name}
        thumbnailUrl={thumb}
        serpapiThumbnail={thumb2}
        colorKey={colorKey}
        className="w-12 h-12 rounded-lg"
      />
      <div className="min-w-0 text-xs space-y-0.5">
        <p className="text-[10px] uppercase tracking-wider text-text-muted">{label}</p>
        <p className="text-sm font-medium text-text-primary truncate">{name}</p>
        {address && (
          <p className="text-text-muted flex items-center gap-1 truncate">
            <MapPin className="w-3 h-3 shrink-0" /> {address}
          </p>
        )}
        {phone && (
          <p className="text-text-muted flex items-center gap-1">
            <Phone className="w-3 h-3 shrink-0" /> {formatPhone(phone)}
          </p>
        )}
      </div>
    </div>
  );
}

export function DuplicatesReview() {
  const queryClient = useQueryClient();

  const { data, isLoading, isError, refetch } = useQuery({
    queryKey: ["duplicate_candidates"],
    queryFn: async () => {
      const supabase = createClient();
      const { data: cands, error } = await supabase
        .from("duplicate_candidates")
        .select("id, place_id, match_place_id, item, city, niche, similarity, distance_m, created_at")
        .eq("status", "pending")
        .order("created_at", { ascending: false })
        .limit(50);
      if (error) throw error;
      const ids = [...new Set((cands ?? []).map((c) => c.match_place_id).filter(Boolean))] as string[];
      const matches: Record<string, MatchShop> = {};
      if (ids.length) {
        const { data: shops, error: shopErr } = await supabase
          .from("cleaned_shops")
          .select("place_id, shop_name, address, phone, niche, thumbnail_url, serpapi_thumbnail")
          .in("place_id", ids);
        if (shopErr) throw shopErr;
        for (const s of shops ?? []) matches[s.place_id] = s as MatchShop;
      }
      return { candidates: (cands ?? []) as Candidate[], matches };
    },
  });

  const review = useMutation({
    mutationFn: async ({ id, action }: { id: string; action: "keep" | "discard" }) => {
      const res = await fetch(`/api/duplicates/${id}/${action}`, { method: "POST" });
      const body = await res.json().catch(() => null);
      if (!res.ok) throw new Error(body?.detail || "Review failed.");
      return action;
    },
    onSuccess: (action) => {
      toast.success(action === "keep" ? "Added as a new lead." : "Discarded — it won't come back.");
      queryClient.invalidateQueries({ queryKey: ["duplicate_candidates"] });
      if (action === "keep") queryClient.invalidateQueries({ queryKey: ["leads"] });
    },
    onError: (err) => toast.error(err instanceof Error ? err.message : "Review failed."),
  });

  const candidates = data?.candidates ?? [];

  return (
    <div className="glass-card p-6 border border-glass-border" data-testid="duplicates-review">
      <div className="flex items-center gap-2 mb-2">
        <Copy className="w-5 h-5 text-accent" />
        <h2 className="text-lg font-bold text-text-primary">Review duplicates</h2>
        {candidates.length > 0 && (
          <span className="ml-1 px-2 py-0.5 rounded-full bg-warning/15 text-warning text-xs font-medium">
            {candidates.length}
          </span>
        )}
      </div>
      <p className="text-sm text-text-muted mb-4">
        Scrapes hold back businesses that look like one already in the CRM (very similar
        name, very close by). Keep it if it&apos;s a different business; discard it if
        it&apos;s the same one.
      </p>

      {isLoading ? (
        <div className="flex justify-center p-6">
          <div className="spinner w-8 h-8" />
        </div>
      ) : isError ? (
        <div className="text-center p-6 border border-dashed border-glass-border rounded-lg text-text-muted">
          <p>Couldn&apos;t load possible duplicates.</p>
          <button onClick={() => refetch()} className="btn-ghost text-sm mt-3">
            Retry
          </button>
        </div>
      ) : candidates.length === 0 ? (
        <p className="text-center p-6 border border-dashed border-glass-border rounded-lg text-sm text-text-muted">
          Nothing to review.
        </p>
      ) : (
        <ul className="space-y-3">
          {candidates.map((c) => {
            const m = c.match_place_id ? data?.matches[c.match_place_id] : undefined;
            const busy = review.isPending && review.variables?.id === c.id;
            return (
              <li
                key={c.id}
                className="rounded-lg border border-glass-border bg-glass-bg p-3"
                data-testid="duplicate-row"
              >
                <div className="flex flex-col sm:flex-row gap-3">
                  <Side
                    label="Found in scrape"
                    name={c.item?.title || "Unknown"}
                    address={c.item?.address}
                    phone={c.item?.phone}
                    thumb={c.item?.thumbnail}
                    thumb2={c.item?.serpapi_thumbnail}
                    colorKey={c.niche}
                  />
                  <Side
                    label="Already in CRM"
                    name={m?.shop_name || c.match_place_id || "—"}
                    address={m?.address}
                    phone={m?.phone}
                    thumb={m?.thumbnail_url}
                    thumb2={m?.serpapi_thumbnail}
                    colorKey={m?.niche}
                  />
                </div>
                <div className="flex flex-wrap items-center justify-between gap-2 mt-3">
                  <p className="text-xs text-text-muted">
                    {c.similarity != null && <>Name {Math.round(c.similarity * 100)}% similar</>}
                    {c.distance_m != null && <> · {Math.round(c.distance_m)} m apart</>}
                    {c.city && <> · {c.niche} in {c.city}</>}
                  </p>
                  <div className="flex gap-2">
                    <button
                      disabled={busy}
                      onClick={() => review.mutate({ id: c.id, action: "keep" })}
                      className="flex items-center gap-1 px-3 py-1.5 text-xs font-medium rounded-lg bg-success/10 text-success hover:bg-success/20 disabled:opacity-50"
                    >
                      <Check className="w-3 h-3" /> Keep as new lead
                    </button>
                    <button
                      disabled={busy}
                      onClick={() => review.mutate({ id: c.id, action: "discard" })}
                      className="flex items-center gap-1 px-3 py-1.5 text-xs font-medium rounded-lg bg-danger/10 text-danger hover:bg-danger/20 disabled:opacity-50"
                    >
                      <X className="w-3 h-3" /> Same business
                    </button>
                  </div>
                </div>
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}
