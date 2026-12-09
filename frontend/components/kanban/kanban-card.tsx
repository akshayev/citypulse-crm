"use client";

import { useState } from "react";
import { useDraggable } from "@dnd-kit/core";
import { CSS } from "@dnd-kit/utilities";
import { Flame, Phone, Globe, MapPin, Sparkles, Ban, Check, Tag } from "lucide-react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { cn, getHeatScoreClass, formatPhone } from "@/lib/utils";
import { useKanbanStore } from "@/store/kanban-store";
import type { Lead } from "./kanban-board";
import { ShopAvatar } from "@/components/leads/shop-avatar";

/** Mirrors backend/scraper/normalize.py GENERIC_HOSTS. */
const GENERIC_HOSTS = new Set([
  "instagram.com",
  "facebook.com",
  "m.facebook.com",
  "fb.com",
  "fb.me",
  "wa.me",
  "wa.link",
  "api.whatsapp.com",
  "whatsapp.com",
  "chat.whatsapp.com",
  "linktr.ee",
  "bit.ly",
  "tinyurl.com",
  "beacons.ai",
  "taplink.cc",
  "linkin.bio",
  "about.me",
  "sites.google.com",
  "google.com",
  "g.page",
  "goo.gl",
  "maps.app.goo.gl",
  "maps.google.com",
  "business.google.com",
  "youtube.com",
  "youtu.be",
  "twitter.com",
  "x.com",
  "linkedin.com",
  "justdial.com",
  "sulekha.com",
  "zomato.com",
  "swiggy.com",
  "practo.com",
  "booksy.com",
  "fresha.com",
  "urbancompany.com",
  "indiamart.com",
  "tripadvisor.com",
  "tripadvisor.in",
  "magicpin.in",
  "nearbuy.com",
]);

interface KanbanCardProps {
  lead: Lead;
  isDragging?: boolean;
}

/**
 * Kanban Card — Draggable lead card
 * Source: 06-UI-UX-Guidelines.md
 *
 * - Heat score badge with color coding
 * - Drag: scale-105 + deeper drop shadow
 * - "Generate AI Pitch" button
 */
export function KanbanCard({ lead, isDragging = false }: KanbanCardProps) {
  const { attributes, listeners, setNodeRef, transform } = useDraggable({
    id: lead.id,
  });

  const { openPitchModal, openLeadDetail, selectedIds, toggleSelect } =
    useKanbanStore();
  const shop = lead.cleaned_shops;
  const isSelected = selectedIds.includes(lead.id);

  const queryClient = useQueryClient();
  const [confirmingReject, setConfirmingReject] = useState(false);

  // Normalise exactly like the backend cleaner (_normalize_phone/_extract_domain)
  // so the DNC registry entries match future scrapes.
  const normalizePhone = (phone: string | null | undefined) => {
    if (!phone) return null;
    let digits = phone.replace(/\D/g, "");
    if (digits.length === 11 && digits.startsWith("1")) digits = digits.slice(1);
    else if (digits.length === 12 && digits.startsWith("91")) digits = digits.slice(2);
    return digits.length === 10 ? digits : phone;
  };
  const extractDomain = (website: string | null | undefined) => {
    if (!website) return null;
    const domain = website
      .replace(/^https?:\/\//i, "")
      .replace(/^www\./i, "")
      .split("/")[0]
      .toLowerCase()
      .trim();
    // Shared hosts (Instagram, WhatsApp links…) must never go on the DNC list:
    // that would block every business using them. place_id covers this lead.
    return domain && !GENERIC_HOSTS.has(domain) ? domain : null;
  };

  const rejectLead = useMutation({
    mutationFn: async () => {
      const { createClient } = await import("@/lib/supabase/client");
      const supabase = createClient();
      const {
        data: { user },
      } = await supabase.auth.getUser();

      // Claim unassigned leads, otherwise RLS blocks the update for sales reps.
      const updates: { status: string; assigned_to?: string } = { status: "lost" };
      if (!lead.assigned_to && user) updates.assigned_to = user.id;

      const { data: updated, error } = await supabase
        .from("crm_leads")
        .update(updates)
        .eq("id", lead.id)
        .select("id");
      if (error) throw error;
      if (!updated?.length) throw new Error("You don't have permission to reject this lead.");

      // Separate rows so the cleaner's phone / domain lookups each match;
      // ignore duplicates (UNIQUE constraints) instead of failing.
      // The place_id row blocks the business itself even with no phone/website,
      // so future scrapes never bring it back.
      const entries: Array<{
        key: "phone" | "website_domain" | "place_id";
        row: Record<string, string>;
      }> = [];
      const phone = normalizePhone(shop?.phone);
      const domain = extractDomain(shop?.website);
      if (phone) entries.push({ key: "phone", row: { phone } });
      if (domain) entries.push({ key: "website_domain", row: { website_domain: domain } });
      if (lead.place_id)
        entries.push({ key: "place_id", row: { place_id: lead.place_id } });

      for (const { key, row } of entries) {
        const { error: dncError } = await supabase.from("dnc_registry").upsert(
          {
            ...row,
            shop_name: shop?.shop_name ?? null,
            reason: "Manually rejected via Kanban",
            blocked_by: user?.id ?? null,
          },
          { onConflict: key, ignoreDuplicates: true }
        );
        if (dncError) throw dncError;
      }
      return entries.filter((e) => e.key !== "place_id").length;
    },
    onMutate: async () => {
      await queryClient.cancelQueries({ queryKey: ["leads"] });
      // The board's query key is ["leads", limit, sortMode]; match by prefix.
      const previous = queryClient.getQueriesData<Lead[]>({ queryKey: ["leads"] });
      queryClient.setQueriesData<Lead[]>({ queryKey: ["leads"] }, (old) =>
        old?.map((l) => (l.id === lead.id ? { ...l, status: "lost" } : l))
      );
      return { previous };
    },
    onSuccess: (blocked) => {
      toast.success(
        blocked
          ? "Lead rejected and added to DNC list."
          : "Lead rejected — it won't be scraped again."
      );
    },
    onError: (err, _vars, context) => {
      toast.error(err instanceof Error ? err.message : "Failed to reject lead.");
      context?.previous.forEach(([key, data]) => queryClient.setQueryData(key, data));
    },
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: ["leads"] });
    },
  });

  const style = transform
    ? {
        transform: CSS.Translate.toString(transform),
      }
    : undefined;

  return (
    <div
      ref={setNodeRef}
      style={style}
      {...listeners}
      {...attributes}
      onClick={() => openLeadDetail(lead.id)}
      className={cn(
        "glass-card p-4 kanban-card cursor-pointer relative",
        isDragging && "kanban-card-dragging",
        isSelected && "ring-2 ring-accent"
      )}
    >
      {/* Selection checkbox — stops drag/click so it only toggles selection */}
      <button
        type="button"
        aria-label={isSelected ? "Deselect lead" : "Select lead"}
        aria-pressed={isSelected}
        onPointerDown={(e) => e.stopPropagation()}
        onClick={(e) => {
          e.stopPropagation();
          toggleSelect(lead.id);
        }}
        className={cn(
          "absolute top-2 right-2 w-5 h-5 rounded-md border flex items-center justify-center transition-colors",
          isSelected
            ? "bg-accent border-accent text-white"
            : "border-glass-border bg-glass-bg text-transparent hover:border-accent"
        )}
      >
        <Check className="w-3 h-3" />
      </button>

      {/* Top row: Shop name + Heat Score */}
      <div className="flex items-start justify-between gap-2 mb-3 pr-7">
        <ShopAvatar
          name={shop?.shop_name || "Unknown Business"}
          thumbnailUrl={shop?.thumbnail_url}
          serpapiThumbnail={shop?.serpapi_thumbnail}
          colorKey={shop?.niche}
          className="w-12 h-12 rounded-lg"
        />
        <h4 className="text-sm font-semibold text-text-primary leading-tight flex-1 self-center">
          {shop?.shop_name || "Unknown Business"}
        </h4>
        <span className={cn("heat-badge shrink-0", getHeatScoreClass(lead.heat_score))}>
          <Flame className="w-3 h-3 mr-1" />
          {lead.heat_score}
        </span>
      </div>

      {/* Details */}
      <div className="space-y-1.5 mb-3">
        {shop?.phone && (
          <div className="flex items-center gap-2 text-xs text-text-secondary">
            <Phone className="w-3 h-3 text-text-muted" />
            {shop.phone ? (
              <a
                href={`tel:${shop.phone.replace(/[^\d+]/g, "")}`}
                onClick={(e) => e.stopPropagation()}
                onPointerDown={(e) => e.stopPropagation()}
                className="hover:text-accent"
              >
                {formatPhone(shop.phone)}
              </a>
            ) : (
              <span>{formatPhone(shop.phone)}</span>
            )}
          </div>
        )}
        {shop?.website && (
          <div className="flex items-center gap-2 text-xs text-text-secondary">
            <Globe className="w-3 h-3 text-text-muted" />
            <span className="truncate">{shop.website}</span>
          </div>
        )}
        {shop?.city && (
          <div className="flex items-center gap-2 text-xs text-text-secondary">
            <MapPin className="w-3 h-3 text-text-muted" />
            <span>{shop.city}</span>
          </div>
        )}
      </div>

      {/* AI Reasoning */}
      {lead.reasoning && (
        <p className="text-xs text-text-muted mb-3 line-clamp-2 italic">
          &ldquo;{lead.reasoning}&rdquo;
        </p>
      )}

      {/* Rating */}
      {shop?.rating != null && shop.rating > 0 && (
        <div className="flex items-center gap-2 text-xs text-text-muted mb-3">
          <span>⭐ {shop.rating}/5.0</span>
          <span>({shop.review_count} reviews)</span>
        </div>
      )}

      {/* Tags */}
      {lead.tags && lead.tags.length > 0 && (
        <div className="flex flex-wrap gap-1.5 mb-3">
          {lead.tags.map((t) => (
            <span
              key={t}
              className="inline-flex items-center gap-1 px-2 py-0.5 rounded-full bg-accent/10 text-accent text-[11px]"
            >
              <Tag className="w-2.5 h-2.5" />
              {t}
            </span>
          ))}
        </div>
      )}

      {/* Card Actions */}
      <div className="flex gap-2">
        <button
          onClick={(e) => {
            e.stopPropagation();
            openPitchModal(lead.id);
          }}
          className="flex-1 flex items-center justify-center gap-1.5 px-3 py-1.5 text-xs font-medium rounded-lg bg-accent/10 text-accent hover:bg-accent/20 transition-colors"
        >
          <Sparkles className="w-3 h-3" />
          AI Pitch
        </button>
        <button
          onClick={(e) => {
            e.stopPropagation();
            if (!confirmingReject) {
              setConfirmingReject(true);
              setTimeout(() => setConfirmingReject(false), 4000);
              return;
            }
            setConfirmingReject(false);
            rejectLead.mutate();
          }}
          disabled={rejectLead.isPending}
          className="px-3 py-1.5 text-xs font-medium rounded-lg bg-danger/10 text-danger hover:bg-danger/20 transition-colors disabled:opacity-50"
          title={
            confirmingReject
              ? "Click again to confirm"
              : "Reject & add to DNC blocklist"
          }
        >
          {confirmingReject ? "Confirm?" : <Ban className="w-3 h-3" />}
        </button>
      </div>
    </div>
  );
}
