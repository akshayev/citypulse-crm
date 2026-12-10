"use client";

import { DncChip, useContactGuard } from "@/components/leads/contact-guard";
import { telLink } from "@/lib/leads/contact";
import { useState } from "react";
import { useDraggable } from "@dnd-kit/core";
import { CSS } from "@dnd-kit/utilities";
import { useRouter } from "next/navigation";
import { Ban, Flame, MapPin, MoveRight, Phone, Sparkles, Star } from "lucide-react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { cn, getHeatScoreClass, formatPhone } from "@/lib/utils";
import { useKanbanStore } from "@/store/kanban-store";
import type { Lead } from "@/lib/leads/types";
import { STAGES } from "@/lib/leads/stages";
import { FollowUpText } from "@/components/leads/follow-up-text";
import { useIsDesktop } from "@/lib/hooks/use-is-desktop";
import { ShopAvatar } from "@/components/leads/shop-avatar";
import { OwnerAvatar } from "@/components/leads/owner-avatar";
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


interface KanbanCardProps {
  lead: Lead;
  isDragging?: boolean;
  /** Move to another stage without dragging (phones, keyboards). */
  onMove?: (lead: Lead, status: Lead["status"]) => void;
}

/** Keeps clicks / pointer / key events inside controls from starting a drag or opening the lead. */
function StopProp({ children, className }: { children: React.ReactNode; className?: string }) {
  const stop = (e: React.SyntheticEvent) => e.stopPropagation();
  return (
    <div role="presentation" className={className} onClick={stop} onPointerDown={stop} onKeyDown={stop}>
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
  const { guard, dialog: contactDialog } = useContactGuard();
  const { attributes, listeners, setNodeRef, transform } = useDraggable({
    id: lead.id,
    data: { lead },
    disabled: !canDrag,
  });
  const router = useRouter();
  const openLead = () => router.push(`/dashboard/leads/${lead.id}`);

  const selectedIds = useKanbanStore((s) => s.selectedIds);
  const toggleSelect = useKanbanStore((s) => s.toggleSelect);
  const shop = lead.cleaned_shops;
  const isSelected = selectedIds.includes(lead.id);

  const queryClient = useQueryClient();
  const [confirmReject, setConfirmReject] = useState(false);


  const rejectLead = useMutation({
    mutationFn: async () => {
      const { createClient } = await import("@/lib/supabase/client");
      const supabase = createClient();
      const {
        data: { user },
      } = await supabase.auth.getUser();

      // Claim unassigned leads, otherwise RLS blocks the update for sales reps.
      const updates: { status: string; lost_reason: string; assigned_to?: string } = {
        status: "lost",
        lost_reason: "do_not_contact",
      };
      if (!lead.assigned_to && user) updates.assigned_to = user.id;

      const { data: updated, error } = await supabase
        .from("crm_leads")
        .update(updates)
        .eq("id", lead.id)
        .select("id");
      if (error) throw error;
      if (!updated?.length) throw new Error("You don't have permission to reject this lead.");

      // "Asked not to be contacted" puts the phone, website and Google listing
      // on the Do-Not-Contact list in the database (Phase 9 trigger).
      return true;
    },
    onSuccess: () => {
      toast.success("Lead rejected and added to the Do-Not-Contact list.");
    },
    onError: (err) => {
      toast.error(err instanceof Error ? err.message : "Failed to reject lead.");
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
      {/* Keyboard: Enter opens the lead, Space drags; the card is a labelled group because it holds buttons. */}
      {/* eslint-disable-next-line jsx-a11y/no-noninteractive-element-interactions */}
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
          if (e.key === "Enter" && e.target === e.currentTarget) openLead();
        }}
        onClick={openLead}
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
              <OwnerAvatar lead={lead} />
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

        {lead.dnc ? (
          <DncChip />
        ) : shop?.phone ? (
          <StopProp>
            <a
              href={telLink(shop.phone)}
              onClick={(e) =>
                guard({ event: e, name, attempts: lead.recent_attempts, dnc: lead.dnc, href: telLink(shop.phone!) })
              }
              className="inline-flex items-center gap-1.5 text-xs text-foreground hover:text-primary"
            >
              <Phone className="size-3 text-muted-foreground" />
              {formatPhone(shop.phone)}
            </a>
          </StopProp>
        ) : null}

        {lead.reasoning && (
          <p className="line-clamp-2 text-xs italic text-muted-foreground">&ldquo;{lead.reasoning}&rdquo;</p>
        )}

        {lead.next_follow_up_at && (
          <p className="text-xs">
            <FollowUpText at={lead.next_follow_up_at} />
          </p>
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
          <Button
            variant="secondary"
            size="sm"
            className="flex-1"
            onClick={() => router.push(`/dashboard/leads/${lead.id}#pitch`)}
          >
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
                  <DropdownMenuItem key={st.id} onSelect={() => onMove(lead, st.id)}>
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

      {contactDialog}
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
