"use client";

import { useRouter } from "next/navigation";
import { Ban, MessageCircle, Phone } from "lucide-react";
import { Button } from "@/components/ui/button";
import { telLink, waLink } from "@/lib/leads/contact";
import type { Lead } from "@/lib/leads/types";
import { useContactGuard } from "./contact-guard";

/**
 * Call / WhatsApp icon buttons for lists. They open the phone or WhatsApp and
 * the lead page with the outcome form ready, so the result gets logged. A
 * business on Do-Not-Contact gets a label instead; past the team's contact cap
 * the rep confirms first.
 */
export function QuickContact({ lead }: { lead: Lead }) {
  const router = useRouter();
  const { guard, dialog } = useContactGuard();
  const phone = lead.cleaned_shops?.phone;
  const name = lead.cleaned_shops?.shop_name || "lead";
  const wa = waLink(phone);
  if (lead.dnc) {
    return (
      <span
        className="inline-flex items-center gap-1 rounded-full border px-2 py-0.5 text-xs text-muted-foreground"
        data-testid="dnc-chip"
      >
        <Ban className="size-3" aria-hidden /> Do not contact
      </span>
    );
  }
  if (!phone) return null;
  const log = (channel: "call" | "whatsapp") => router.push(`/dashboard/leads/${lead.id}?log=${channel}`);
  const check = (e: React.MouseEvent, href: string, channel: "call" | "whatsapp") =>
    guard({
      event: e,
      name,
      attempts: lead.recent_attempts,
      dnc: lead.dnc,
      href,
      external: channel === "whatsapp",
      onProceed: () => log(channel),
    });

  return (
    <div className="flex gap-1.5">
      <Button asChild variant="outline" size="icon" className="size-9">
        <a href={telLink(phone)} onClick={(e) => check(e, telLink(phone), "call")} aria-label={`Call ${name}`}>
          <Phone className="size-4" />
        </a>
      </Button>
      {wa && (
        <Button asChild variant="outline" size="icon" className="size-9">
          <a
            href={wa}
            target="_blank"
            rel="noopener noreferrer"
            onClick={(e) => check(e, wa, "whatsapp")}
            aria-label={`WhatsApp ${name}`}
          >
            <MessageCircle className="size-4" />
          </a>
        </Button>
      )}
      {dialog}
    </div>
  );
}
