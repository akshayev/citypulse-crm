"use client";

import { useState } from "react";
import { useDraggable } from "@dnd-kit/core";
import { CSS } from "@dnd-kit/utilities";
import { Ban, Flame, MapPin, MoveRight, Phone, Sparkles, Star } from "lucide-react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { cn, getHeatScoreClass, formatPhone } from "@/lib/utils";
import { useKanbanStore } from "@/store/kanban-store";
import type { Lead } from "./kanban-board";
import { useIsDesktop } from "@/lib/hooks/use-is-desktop";
import { ShopAvatar } from "@/components/leads/shop-avatar";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";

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

const STAGES = [
  { id: "new", label: "New" },
  { id: "contacting", label: "Contacting" },
  { id: "won", label: "Won" },
  { id: "lost", label: "Lost" },
] as const;

interface KanbanCardProps {
  lead: Lead;
  isDragging?: boolean;
  /** Move to another stage without dragging (phones, keyboards). */
  onMove?: (leadId: string, status: Lead["status"], assignedTo: string | null) => void;
}

/** Keeps clicks / pointer / key events inside controls from starting a drag or opening the lead. */
function StopProp({ children, className }: { children: React.ReactNode; className?: string }) {
  const stop = (e: React.SyntheticEvent) => e.stopPropagation();
  return (
    <div className={className} onClick={stop} onPointerDown={stop} onKeyDown={stop}>
      {children}
    </div>
  );
}

/**
 * Kanban Card — Draggable lead card
 * Source: 06-UI-UX-Guidelines.md
 *
 * - Heat score badge with color coding
 * - Drag: scale-105 + deeper drop shadow
 * - "Generate AI Pitch" button
 */
export function KanbanCard({ lead, isDragging = false, onMove }: KanbanCardProps) {
  // Phones show one column at a time, so there is nowhere to drop: dragging is off
  // and the Move button changes the stage. This keeps swipe-scrolling from moving cards.
  const canDrag = useIsDesktop();
  const { attributes, listeners, setNodeRef, transform } = useDraggable({
    id: lead.id,
    disabled: !canDrag,
  });

  const { openPitchModal, openLeadDetail, selectedIds, toggleSelect } =
    useKanbanStore();
  const shop = lead.cleaned_shops;
  const isSelected = selectedIds.includes(lead.id);

  const queryClient = useQueryClient();
  const [confirmReject, setConfirmReject] = useState(false);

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

  const visibleTags = (lead.tags ?? []).slice(0, 3);
  const extraTags = (lead.tags ?? []).length - visibleTags.length;
  const name = shop?.shop_name || "Unknown Business";

  return (
    <>
      <div
        ref={setNodeRef}
        style={style}
        {...listeners}
        {...attributes}
        // A card holds its own buttons/links, so it is a group rather than a button.
        role="group"
        onKeyDown={(e) => {
          listeners?.onKeyDown?.(e);
          // Enter opens the lead; Space starts a keyboard drag (see sensors).
          if (e.key === "Enter" && e.target === e.currentTarget) openLeadDetail(lead.id);
        }}
        onClick={() => openLeadDetail(lead.id)}
        aria-label={`${name}, heat ${lead.heat_score}`}
        className={cn(
          "relative cursor-pointer space-y-2.5 rounded-xl border bg-card p-3 text-card-foreground shadow-sm transition-shadow hover:shadow-md",
          isDragging && "cursor-grabbing shadow-xl ring-1 ring-primary/40",
          isSelected && "ring-2 ring-primary"
        )}
      >
        <div className="flex items-start gap-3">
          <ShopAvatar
            name={name}
            thumbnailUrl={shop?.thumbnail_url}
            serpapiThumbnail={shop?.serpapi_thumbnail}
            colorKey={shop?.niche}
            className="size-11 rounded-lg"
          />
          <div className="min-w-0 flex-1">
            <h4 className="line-clamp-2 text-sm font-semibold leading-snug text-foreground">{name}</h4>
            <p className="mt-0.5 flex flex-wrap items-center gap-x-2 text-xs text-muted-foreground">
              {shop?.city && (
                <span className="inline-flex items-center gap-1">
                  <MapPin className="size-3" />
                  {shop.city}
                </span>
              )}
              {shop?.rating != null && shop.rating > 0 && (
                <span className="inline-flex items-center gap-1">
                  <Star className="size-3 fill-amber-400 text-amber-400" />
                  {shop.rating} ({shop.review_count})
                </span>
              )}
            </p>
          </div>
          <div className="flex flex-col items-end gap-1.5">
            <span
              className={cn(
                "inline-flex items-center gap-1 rounded-md px-1.5 py-0.5 text-xs font-semibold",
                getHeatScoreClass(lead.heat_score)
              )}
              title="Heat score"
            >
              <Flame className="size-3" />
              {lead.heat_score}
            </span>
            <StopProp>
              <Checkbox
                checked={isSelected}
                onCheckedChange={() => toggleSelect(lead.id)}
                aria-label={isSelected ? "Deselect lead" : "Select lead"}
              />
            </StopProp>
          </div>
        </div>

        {shop?.phone && (
          <StopProp>
            <a
              href={`tel:${shop.phone.replace(/[^\d+]/g, "")}`}
              className="inline-flex items-center gap-1.5 text-xs text-foreground hover:text-primary"
            >
              <Phone className="size-3 text-muted-foreground" />
              {formatPhone(shop.phone)}
            </a>
          </StopProp>
        )}

        {lead.reasoning && (
          <p className="line-clamp-2 text-xs italic text-muted-foreground">&ldquo;{lead.reasoning}&rdquo;</p>
        )}

        {visibleTags.length > 0 && (
          <div className="flex flex-wrap gap-1">
            {visibleTags.map((t) => (
              <Badge key={t} variant="secondary" className="font-normal">
                {t}
              </Badge>
            ))}
            {extraTags > 0 && (
              <Badge variant="outline" className="font-normal text-muted-foreground">
                +{extraTags}
              </Badge>
            )}
          </div>
        )}

        <StopProp className="flex gap-1.5">
          <Button variant="secondary" size="sm" className="flex-1" onClick={() => openPitchModal(lead.id)}>
            <Sparkles className="size-3.5" />
            AI pitch
          </Button>
          {onMove && (
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button variant="outline" size="sm" aria-label={`Move ${name} to another stage`}>
                  <MoveRight className="size-3.5" />
                  <span className="sr-only md:not-sr-only">Move</span>
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end">
                {STAGES.filter((st) => st.id !== lead.status).map((st) => (
                  <DropdownMenuItem key={st.id} onSelect={() => onMove(lead.id, st.id, lead.assigned_to)}>
                    {st.label}
                  </DropdownMenuItem>
                ))}
              </DropdownMenuContent>
            </DropdownMenu>
          )}
          <Button
            variant="ghost"
            size="sm"
            className="text-destructive hover:bg-destructive/10 hover:text-destructive"
            onClick={() => setConfirmReject(true)}
            disabled={rejectLead.isPending || lead.status === "lost"}
            aria-label={`Reject ${name}`}
            title="Reject and add to the do-not-contact list"
          >
            <Ban className="size-3.5" />
          </Button>
        </StopProp>
      </div>

      <AlertDialog open={confirmReject} onOpenChange={setConfirmReject}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Reject {name}?</AlertDialogTitle>
            <AlertDialogDescription>
              It moves to Lost and is added to the do-not-contact list, so future scrapes never bring it back.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Keep lead</AlertDialogCancel>
            <AlertDialogAction
              className="bg-destructive text-white hover:bg-destructive/90"
              onClick={() => rejectLead.mutate()}
            >
              Reject lead
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
