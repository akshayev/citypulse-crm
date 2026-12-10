"use client";

import { useCallback, useState } from "react";
import { Ban } from "lucide-react";
import { toast } from "sonner";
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
import { useTeamSettings } from "@/lib/analytics/data";
import { overContactCap } from "@/lib/compliance";

/** Stands in for Call / WhatsApp on a business that mustn't be contacted. */
export function DncChip() {
  return (
    <span
      className="inline-flex items-center gap-1 rounded-full border px-2 py-0.5 text-xs text-muted-foreground"
      data-testid="dnc-chip"
    >
      <Ban className="size-3" aria-hidden /> Do not contact
    </span>
  );
}

interface Pending {
  name: string;
  attempts: number;
  href: string;
  external: boolean;
  onProceed?: () => void;
}

export interface GuardInput {
  /** The click on the Call / WhatsApp link. */
  event: React.MouseEvent;
  name: string;
  attempts: number | undefined;
  dnc: boolean | undefined;
  href: string;
  /** WhatsApp opens in a new tab; a call replaces the page's location. */
  external?: boolean;
  /** Runs when the contact goes ahead (e.g. open the outcome form). */
  onProceed?: () => void;
}

/**
 * Phase 9 contact rules for Call / WhatsApp links:
 * - a business on Do-Not-Contact can't be contacted from the app;
 * - at or past the team's cap (default 3 tries in 7 days) the rep confirms first.
 * The cap is a warning only; the server never blocks a contact.
 */
export function useContactGuard() {
  const { data: settings } = useTeamSettings();
  const [pending, setPending] = useState<Pending | null>(null);
  const cap = settings?.contact_cap ?? 3;
  const days = settings?.contact_window_days ?? 7;

  const guard = useCallback(
    ({ event, name, attempts, dnc, href, external = false, onProceed }: GuardInput) => {
      if (dnc) {
        event.preventDefault();
        toast.error(`${name} is on the Do-Not-Contact list.`);
        return;
      }
      if (overContactCap(attempts, cap)) {
        event.preventDefault();
        setPending({ name, attempts: attempts ?? 0, href, external, onProceed });
        return;
      }
      onProceed?.();
    },
    [cap]
  );

  function proceed() {
    if (!pending) return;
    const p = pending;
    setPending(null);
    if (p.external) window.open(p.href, "_blank", "noopener,noreferrer");
    else window.location.href = p.href;
    p.onProceed?.();
  }

  const dialog = (
    <AlertDialog open={!!pending} onOpenChange={(o) => !o && setPending(null)}>
      <AlertDialogContent data-testid="contact-cap-dialog">
        <AlertDialogHeader>
          <AlertDialogTitle>Contact {pending?.name} again?</AlertDialogTitle>
          <AlertDialogDescription>
            You&apos;ve called or messaged them {pending?.attempts} time{pending?.attempts === 1 ? "" : "s"} in the last{" "}
            {days} days. Too many tries can feel like pestering, and the team&apos;s limit is {cap}.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel>Not now</AlertDialogCancel>
          <AlertDialogAction onClick={proceed}>Contact anyway</AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );

  return { guard, dialog, cap, days };
}
