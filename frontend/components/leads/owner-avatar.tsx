"use client";

import { cn } from "@/lib/utils";
import { initials } from "@/lib/team/data";
import type { Lead } from "@/lib/leads/types";

/** Owner initials for cards: "AM" with "Owner: Asha Menon" on hover and for screen readers. */
export function OwnerAvatar({ lead, className }: { lead: Pick<Lead, "owner" | "owner_name">; className?: string }) {
  if (!lead.owner || lead.owner === "unassigned") return null;
  const name = lead.owner === "you" ? "You" : lead.owner_name || "A teammate";
  return (
    <span
      title={`Owner: ${name}`}
      className={cn(
        "inline-flex size-5 shrink-0 items-center justify-center rounded-full text-[10px] font-semibold",
        lead.owner === "you" ? "bg-primary text-primary-foreground" : "bg-muted text-foreground ring-1 ring-border",
        className
      )}
    >
      <span aria-hidden>{lead.owner === "you" ? "Me" : initials(name)}</span>
      <span className="sr-only">Owner: {name}</span>
    </span>
  );
}

/** "You", the owner's name, or "Unassigned" — for lists. */
export function ownerText(lead: Pick<Lead, "owner" | "owner_name">) {
  if (lead.owner === "you") return "You";
  if (lead.owner === "teammate") return lead.owner_name || "A teammate";
  return "Unassigned";
}
