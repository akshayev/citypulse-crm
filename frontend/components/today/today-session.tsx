"use client";

import { useEffect, useRef, useState } from "react";
import Link from "next/link";
import { ChevronLeft, ExternalLink, MessageCircle, NotebookPen, Phone, SkipForward } from "lucide-react";
import { toast } from "sonner";
import { HeatChip } from "@/components/leads/heat-chip";
import { OutcomeForm } from "@/components/leads/outcome-dialog";
import { ShopAvatar } from "@/components/leads/shop-avatar";
import { SnoozeMenu } from "@/components/leads/snooze-menu";
import { StageBadge } from "@/components/leads/stage-badge";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogTitle } from "@/components/ui/dialog";
import { Skeleton } from "@/components/ui/skeleton";
import { telLink, waLink } from "@/lib/leads/contact";
import { useContactGuard } from "@/components/leads/contact-guard";
import { useLeadCompliance } from "@/lib/compliance";
import { TODAY_BUCKETS, useLead, type TodayItem } from "@/lib/leads/data";
import { followUpLabel } from "@/lib/leads/dates";
import { outcomeLabel, type Channel } from "@/lib/leads/outcomes";
import { scoreFactors } from "@/lib/leads/score";
import { cn, formatPhone } from "@/lib/utils";

type Result = "logged" | "snoozed";

/**
 * Work through the queue one lead at a time. `items` is a snapshot taken when
 * the session starts, so leads don't jump around while they are being handled.
 */
export function TodaySession({ items, onClose }: { items: TodayItem[]; onClose: () => void }) {
  const [index, setIndex] = useState(0);
  const [results, setResults] = useState<Record<string, Result>>({});
  const [logging, setLogging] = useState<Channel | null>(null);
  const [snoozeOpen, setSnoozeOpen] = useState(false);
  const panel = useRef<HTMLDivElement>(null);

  const item = items[index];
  const done = !item;

  function go(to: number) {
    setLogging(null);
    setSnoozeOpen(false);
    setIndex(Math.max(0, Math.min(items.length, to)));
    // Keep the keyboard shortcuts working after the buttons change.
    requestAnimationFrame(() => panel.current?.focus());
  }

  function finish(id: string, result: Result) {
    setResults((r) => ({ ...r, [id]: result }));
    go(index + 1);
  }

  const logged = Object.values(results).filter((r) => r === "logged").length;
  const snoozed = Object.values(results).filter((r) => r === "snoozed").length;

  function onKeyDown(e: React.KeyboardEvent) {
    const target = e.target as HTMLElement;
    if (e.metaKey || e.ctrlKey || e.altKey || logging || done) return;
    // A dialog opened from here (the contact warning) keeps its keys to itself.
    if (target.closest("input, textarea, select, [role=menu], [role=alertdialog]")) return;
    const key = e.key.toLowerCase();
    const call = panel.current?.querySelector<HTMLElement>("[data-action=call]");
    const whatsapp = panel.current?.querySelector<HTMLElement>("[data-action=whatsapp]");
    if (key === "j" || e.key === "ArrowRight") go(index + 1);
    else if (key === "k" || e.key === "ArrowLeft") go(index - 1);
    else if (key === "l") setLogging("call");
    else if (key === "z") setSnoozeOpen(true);
    else if (key === "c") call?.click();
    else if (key === "w") whatsapp?.click();
    else return;
    e.preventDefault();
  }

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent
        data-testid="today-session"
        className="flex h-dvh max-w-none flex-col gap-0 overflow-hidden rounded-none p-0 pt-[env(safe-area-inset-top)] pb-[env(safe-area-inset-bottom)] sm:h-auto sm:max-h-[90dvh] sm:max-w-lg sm:rounded-lg"
        onOpenAutoFocus={(e) => {
          e.preventDefault();
          panel.current?.focus();
        }}
        onEscapeKeyDown={(e) => {
          // Esc leaves the outcome form first, then the session.
          if (logging) {
            e.preventDefault();
            go(index);
          }
        }}
      >
        {/* Shortcut keys for the focused session; every action also has its own button. */}
        {/* eslint-disable-next-line jsx-a11y/no-static-element-interactions */}
        <div ref={panel} tabIndex={-1} onKeyDown={onKeyDown} className="flex min-h-0 flex-1 flex-col outline-none">
          <div className="border-b px-4 py-3 pr-12">
            <DialogTitle className="text-sm" data-testid="session-progress">
              {done ? "Session complete" : `${index + 1} of ${items.length}`}
            </DialogTitle>
            <DialogDescription className="text-xs">
              {done ? "Nice work." : TODAY_BUCKETS.find((b) => b.id === item.bucket)?.title}
            </DialogDescription>
            <div className="mt-2 h-1 overflow-hidden rounded-full bg-muted" aria-hidden>
              <div className="h-full bg-primary transition-all" style={{ width: `${(index / items.length) * 100}%` }} />
            </div>
          </div>

          {done ? (
            <div className="flex flex-1 flex-col items-center justify-center gap-3 p-8 text-center">
              <p className="text-base font-medium" data-testid="session-summary">
                Done: {logged} logged · {snoozed} snoozed · {items.length - logged - snoozed} skipped
              </p>
              <Button onClick={onClose}>Back to Today</Button>
            </div>
          ) : (
            <SessionLead
              key={item.lead.id}
              item={item}
              logging={logging}
              setLogging={setLogging}
              snoozeOpen={snoozeOpen}
              setSnoozeOpen={setSnoozeOpen}
              onBack={index > 0 ? () => go(index - 1) : undefined}
              onSkip={() => go(index + 1)}
              onDone={finish}
              onClose={onClose}
            />
          )}
        </div>
      </DialogContent>
    </Dialog>
  );
}

function SessionLead({
  item,
  logging,
  setLogging,
  snoozeOpen,
  setSnoozeOpen,
  onBack,
  onSkip,
  onDone,
  onClose,
}: {
  item: TodayItem;
  logging: Channel | null;
  setLogging: (c: Channel | null) => void;
  snoozeOpen: boolean;
  setSnoozeOpen: (o: boolean) => void;
  onBack?: () => void;
  onSkip: () => void;
  onDone: (id: string, result: Result) => void;
  onClose: () => void;
}) {
  // The snapshot shows at once; the fresh row replaces it (and reveals a lead a teammate took).
  const { data, isSuccess } = useLead(item.lead.id);
  const gone = isSuccess && data === null;
  const lead = data ?? item.lead;
  const shop = lead.cleaned_shops;
  const name = shop?.shop_name || "Unknown business";
  const wa = waLink(shop?.phone, lead.pitch_script ?? undefined);
  // Contact count and Do-Not-Contact flag, refreshed after each log; the queue
  // snapshot covers the moment before they arrive.
  const { guard, dialog: contactDialog } = useContactGuard();
  const { data: compliance } = useLeadCompliance(item.lead.id);
  const attempts = compliance?.recent_attempts ?? item.lead.recent_attempts;
  const dnc = compliance?.dnc ?? item.lead.dnc;

  function taken() {
    toast.error(`${name} was taken by a teammate.`);
    onSkip();
  }

  useEffect(() => {
    if (gone) taken();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [gone]);

  if (gone) return <Skeleton className="m-4 h-40" />;

  if (logging) {
    return (
      <div className="min-h-0 flex-1 overflow-y-auto p-4">
        <p className="mb-3 text-sm font-medium">{name}</p>
        <OutcomeForm
          lead={lead}
          initialChannel={logging}
          onSaved={() => onDone(lead.id, "logged")}
          onCancel={() => setLogging(null)}
          onTaken={taken}
        />
      </div>
    );
  }

  return (
    <>
      <div className="min-h-0 flex-1 space-y-4 overflow-y-auto p-4">
        <div className="flex gap-3">
          <ShopAvatar
            name={name}
            thumbnailUrl={shop?.thumbnail_url}
            serpapiThumbnail={shop?.serpapi_thumbnail}
            colorKey={shop?.niche}
            className="size-16 shrink-0 rounded-lg"
          />
          <div className="min-w-0">
            <h2 className="text-lg font-semibold leading-tight" data-testid="session-name">
              {name}
            </h2>
            <p className="text-sm text-muted-foreground">{[shop?.niche, shop?.city].filter(Boolean).join(" · ")}</p>
            <div className="mt-1.5 flex flex-wrap gap-1.5">
              <StageBadge status={lead.status} />
              <HeatChip score={lead.heat_score} label="Heat " />
            </div>
          </div>
        </div>

        <dl className="space-y-1 text-sm">
          {lead.next_follow_up_at && (
            <div className="flex gap-2">
              <dt className="w-24 shrink-0 text-muted-foreground">Follow up</dt>
              <dd className="font-medium">{followUpLabel(lead.next_follow_up_at)}</dd>
            </div>
          )}
          {lead.last_outcome && (
            <div className="flex gap-2">
              <dt className="w-24 shrink-0 text-muted-foreground">Last time</dt>
              <dd>{outcomeLabel(lead.last_outcome)}</dd>
            </div>
          )}
          {shop?.phone && (
            <div className="flex gap-2">
              <dt className="w-24 shrink-0 text-muted-foreground">Phone</dt>
              <dd className="tabular-nums">{formatPhone(shop.phone)}</dd>
            </div>
          )}
        </dl>

        <ul className="flex flex-wrap gap-1.5" aria-label="Why this lead">
          {scoreFactors(shop).map((f) => (
            <li
              key={f.label}
              className={cn(
                "rounded-full border px-2.5 py-1 text-xs",
                f.opportunity
                  ? "border-amber-500/30 bg-amber-100 text-amber-900 dark:bg-amber-500/15 dark:text-amber-300"
                  : "text-muted-foreground"
              )}
            >
              {f.label}
            </li>
          ))}
        </ul>

        {lead.pitch_script && (
          // Focusable so keyboard users can scroll a long message (axe: scrollable-region-focusable).
          // eslint-disable-next-line jsx-a11y/no-noninteractive-tabindex
          <p className="max-h-32 overflow-y-auto whitespace-pre-wrap rounded-lg border bg-muted/40 p-3 text-sm" tabIndex={0}>
            {lead.pitch_script}
          </p>
        )}
      </div>

      <div className="space-y-2 border-t p-3">
        <div className="flex gap-2">
          {dnc ? (
            <p className="flex-1 rounded-md border px-3 py-2 text-sm text-muted-foreground" data-testid="dnc-note">
              On the Do-Not-Contact list
            </p>
          ) : shop?.phone ? (
            <Button asChild className="flex-1">
              <a
                data-action="call"
                href={telLink(shop.phone)}
                onClick={(e) =>
                  guard({ event: e, name, attempts, dnc, href: telLink(shop.phone!), onProceed: () => setLogging("call") })
                }
              >
                <Phone className="size-4" /> Call
              </a>
            </Button>
          ) : (
            <Button className="flex-1" disabled title="No phone number">
              <Phone className="size-4" /> Call
            </Button>
          )}
          {dnc ? null : wa ? (
            <Button asChild variant="secondary" className="flex-1">
              <a
                data-action="whatsapp"
                href={wa}
                target="_blank"
                rel="noopener noreferrer"
                onClick={(e) =>
                  guard({ event: e, name, attempts, dnc, href: wa, external: true, onProceed: () => setLogging("whatsapp") })
                }
              >
                <MessageCircle className="size-4" /> WhatsApp
              </a>
            </Button>
          ) : (
            <Button variant="secondary" className="flex-1" disabled title="Not a mobile number">
              <MessageCircle className="size-4" /> WhatsApp
            </Button>
          )}
          <Button variant="outline" onClick={() => setLogging("call")}>
            <NotebookPen className="size-4" /> Log
          </Button>
        </div>
        <div className="flex items-center gap-2">
          <Button variant="ghost" size="sm" onClick={onBack} disabled={!onBack}>
            <ChevronLeft className="size-4" /> Back
          </Button>
          <SnoozeMenu
            lead={lead}
            label
            open={snoozeOpen}
            onOpenChange={setSnoozeOpen}
            onSnoozed={() => onDone(lead.id, "snoozed")}
          />
          <Button asChild variant="ghost" size="sm" onClick={onClose}>
            <Link href={`/dashboard/leads/${lead.id}`}>
              <ExternalLink className="size-4" /> Open
            </Link>
          </Button>
          <Button variant="outline" size="sm" className="ml-auto" onClick={onSkip}>
            Skip <SkipForward className="size-4" />
          </Button>
        </div>
        <p className="hidden text-center text-[11px] text-muted-foreground sm:block">
          j next · k back · c call · w WhatsApp · l log · z snooze · Esc close
        </p>
      </div>
      {contactDialog}
    </>
  );
}
