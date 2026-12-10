"use client";

export const dynamic = "force-dynamic";

import { use, useEffect, useState } from "react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { format } from "date-fns";
import {
  ArrowLeft,
  Ban,
  Calendar,
  Clock,
  ExternalLink,
  Flame,
  Globe,
  MapPin,
  MessageCircle,
  NotebookPen,
  Phone,
  Route,
  Star,
} from "lucide-react";
import { OwnerControl, useOwnerLabel } from "@/components/leads/owner-control";
import { useContactGuard } from "@/components/leads/contact-guard";
import { ForgetBusiness } from "@/components/leads/forget-business";
import { SOURCE_LABEL, attemptsLabel, overContactCap, useLeadCompliance, type LeadCompliance } from "@/lib/compliance";
import { useRole } from "@/lib/hooks/use-role";
import { VisitControls } from "@/components/visits/visit-controls";
import { FollowUpPicker } from "@/components/leads/follow-up-picker";
import { HeatChip } from "@/components/leads/heat-chip";
import { LeadActivity } from "@/components/leads/lead-activity";
import { LeadTagsEditor } from "@/components/leads/lead-tags-editor";
import { OutcomeDialog } from "@/components/leads/outcome-dialog";
import { PitchPanel } from "@/components/leads/pitch-panel";
import { ShopAvatar, googleMapsUrl } from "@/components/leads/shop-avatar";
import { useStageChange } from "@/components/leads/stage-change";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { directionsUrl, telLink, waLink } from "@/lib/leads/contact";
import { useLead } from "@/lib/leads/data";
import { lostReasonLabel, type Channel } from "@/lib/leads/outcomes";
import { scoreFactors } from "@/lib/leads/score";
import { STAGES, type LeadStatus } from "@/lib/leads/stages";
import type { Lead } from "@/lib/leads/types";
import { cn, formatPhone } from "@/lib/utils";

function InfoRow({ icon: Icon, label, children }: { icon: typeof Phone; label: string; children: React.ReactNode }) {
  return (
    <div className="flex items-start gap-3">
      <Icon className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
      <div className="min-w-0">
        <p className="text-xs text-muted-foreground">{label}</p>
        <div className="text-sm font-medium">{children}</div>
      </div>
    </div>
  );
}

function BackLink() {
  return (
    <Link href="/dashboard/leads" className="inline-flex items-center gap-1 text-sm text-muted-foreground hover:text-foreground">
      <ArrowLeft className="size-4" /> Leads
    </Link>
  );
}

/** Call / WhatsApp / Directions / Log. Calling or messaging opens the outcome form for later. */
function Actions({
  lead,
  compliance,
  onLog,
  className,
}: {
  lead: Lead;
  compliance: LeadCompliance | null | undefined;
  onLog: (c: Channel) => void;
  className?: string;
}) {
  const shop = lead.cleaned_shops;
  const wa = waLink(shop?.phone);
  const grow = "flex-1 md:flex-none";
  const { guard, dialog } = useContactGuard();
  const dnc = !!compliance?.dnc;
  // Until the Do-Not-Contact answer is in (or if it fails), don't offer contact.
  const checking = compliance === undefined;
  const name = shop?.shop_name || "this business";
  const check = (e: React.MouseEvent, href: string, channel: "call" | "whatsapp") =>
    guard({
      event: e,
      name,
      attempts: compliance?.recent_attempts,
      dnc,
      href,
      external: channel === "whatsapp",
      onProceed: () => onLog(channel),
    });
  return (
    <div className={cn("flex gap-2", className)} data-testid="lead-actions">
      {dnc ? (
        <Button size="sm" className={grow} disabled title="On the Do-Not-Contact list">
          <Ban className="size-3.5" /> Do not contact
        </Button>
      ) : checking ? (
        <Button size="sm" className={grow} disabled title="Checking the Do-Not-Contact list">
          <Phone className="size-3.5" /> Call
        </Button>
      ) : shop?.phone ? (
        <Button asChild size="sm" className={grow}>
          <a href={telLink(shop.phone)} onClick={(e) => check(e, telLink(shop.phone!), "call")}>
            <Phone className="size-3.5" /> Call
          </a>
        </Button>
      ) : (
        <Button size="sm" className={grow} disabled title="No phone number">
          <Phone className="size-3.5" /> Call
        </Button>
      )}
      {dnc ? null : checking ? (
        <Button size="sm" variant="secondary" className={grow} disabled title="Checking the Do-Not-Contact list">
          <MessageCircle className="size-3.5" /> WhatsApp
        </Button>
      ) : wa ? (
        <Button asChild size="sm" variant="secondary" className={grow}>
          <a href={wa} target="_blank" rel="noopener noreferrer" onClick={(e) => check(e, wa, "whatsapp")}>
            <MessageCircle className="size-3.5" /> WhatsApp
          </a>
        </Button>
      ) : (
        <Button size="sm" variant="secondary" className={grow} disabled title="Not a mobile number">
          <MessageCircle className="size-3.5" /> WhatsApp
        </Button>
      )}
      {shop && (
        <Button asChild size="sm" variant="outline" className={grow}>
          <a href={directionsUrl(shop)} target="_blank" rel="noopener noreferrer">
            <Route className="size-3.5" /> <span className="sr-only sm:not-sr-only">Directions</span>
          </a>
        </Button>
      )}
      <Button size="sm" variant="outline" className={grow} onClick={() => onLog("call")}>
        <NotebookPen className="size-3.5" /> Log
      </Button>
      {dialog}
    </div>
  );
}

/** "Found on Google Maps on 3 Dec 2026 · scrape of salons in Kochi by Asha". */
function SourceLine({ lead, compliance }: { lead: Lead; compliance: LeadCompliance | null | undefined }) {
  const when = compliance?.first_seen_at ?? lead.created_at;
  const where = SOURCE_LABEL[compliance?.source ?? ""] ?? "Google Maps";
  const run = compliance?.run;
  return (
    <span data-testid="lead-source">
      Found on {where} on {format(new Date(when), "d MMM yyyy")}
      {run?.niche && run.city && (
        <span className="font-normal text-muted-foreground">
          {" "}
          · {run.trigger === "schedule" ? "scheduled scrape" : "scrape"} of {run.niche} in {run.city}
        </span>
      )}
      {compliance?.first_seen_by && <span className="font-normal text-muted-foreground"> by {compliance.first_seen_by}</span>}
    </span>
  );
}

function LeadView({ lead }: { lead: Lead }) {
  const router = useRouter();
  const search = useSearchParams();
  const { requestStage, dialog } = useStageChange();
  const logParam = search.get("log") as Channel | null;
  const [logging, setLogging] = useState<Channel | null>(
    logParam && ["call", "whatsapp", "visit"].includes(logParam) ? logParam : null
  );

  const shop = lead.cleaned_shops;
  const name = shop?.shop_name || "Unknown business";
  const owner = useOwnerLabel(lead);
  const { isAdmin } = useRole();
  const { data: compliance } = useLeadCompliance(lead.id);
  const attempts = compliance?.recent_attempts ?? 0;

  // The board's "AI pitch" button links to #pitch.
  useEffect(() => {
    if (window.location.hash === "#pitch") document.getElementById("pitch")?.scrollIntoView();
  }, []);

  function closeLog() {
    setLogging(null);
    if (logParam) router.replace(`/dashboard/leads/${lead.id}`);
  }

  return (
    <div className="mx-auto max-w-5xl animate-fade-in space-y-4 pb-16 md:pb-0">
      <BackLink />

      <Card className="gap-4 overflow-hidden p-4">
        <div className="flex flex-col gap-4 sm:flex-row">
          <ShopAvatar
            name={name}
            thumbnailUrl={shop?.thumbnail_url}
            serpapiThumbnail={shop?.serpapi_thumbnail}
            colorKey={shop?.niche}
            variant="banner"
            className="h-40 w-full shrink-0 rounded-lg sm:h-32 sm:w-44"
          />
          <div className="min-w-0 flex-1 space-y-2.5">
            <div>
              <h2 className="text-xl font-semibold leading-tight">{name}</h2>
              <p className="text-sm text-muted-foreground">
                {[shop?.niche, shop?.city].filter(Boolean).join(" · ")} · {owner}
              </p>
            </div>
            <div className="flex flex-wrap items-center gap-2">
              <HeatChip score={lead.heat_score} label="Heat " />
              <select
                aria-label="Stage"
                data-testid="stage-select"
                value={lead.status}
                onChange={(e) => requestStage(lead, e.target.value as LeadStatus)}
                className="h-8 rounded-md border border-input bg-background px-2 text-sm font-medium outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40"
              >
                {STAGES.map((s) => (
                  <option key={s.id} value={s.id}>
                    {s.label}
                  </option>
                ))}
              </select>
              {lead.status !== "won" && lead.status !== "lost" && <FollowUpPicker lead={lead} />}
            </div>
            <OwnerControl lead={lead} />
            <VisitControls lead={lead} />
            {compliance && attempts > 0 && (
              <p
                data-testid="attempts-chip"
                className={cn(
                  "w-fit rounded-full border px-2.5 py-0.5 text-xs",
                  overContactCap(attempts, compliance.contact_cap)
                    ? "border-amber-500/40 bg-amber-100 text-amber-900 dark:bg-amber-500/15 dark:text-amber-300"
                    : "text-muted-foreground"
                )}
              >
                {attemptsLabel(attempts, compliance.contact_window_days)}
              </p>
            )}
            <Actions lead={lead} compliance={compliance} onLog={setLogging} className="hidden md:flex" />
          </div>
        </div>
        {compliance?.dnc && (
          <p
            role="status"
            data-testid="dnc-banner"
            className="flex items-start gap-2 rounded-lg border border-destructive/40 px-3 py-2 text-sm"
          >
            <Ban className="mt-0.5 size-4 shrink-0 text-destructive" aria-hidden />
            <span>
              <span className="font-medium">Do not contact.</span>{" "}
              <span className="text-muted-foreground">
                {compliance.dnc_reason || "This business is on the Do-Not-Contact list."} Calls and messages are turned off.
              </span>
            </span>
          </p>
        )}
        {compliance?.anonymised_at && (
          <p className="rounded-lg border bg-muted/50 px-3 py-2 text-sm text-muted-foreground" data-testid="anonymised-note">
            Contact details and notes were removed on {format(new Date(compliance.anonymised_at), "d MMM yyyy")}, a year
            after this lead was lost.
          </p>
        )}
        {lead.status === "lost" && (
          <p className="rounded-lg border bg-muted/50 px-3 py-2 text-sm">
            Lost: <span className="font-medium">{lostReasonLabel(lead.lost_reason)}</span>
            {lead.lost_note && <span className="text-muted-foreground"> — {lead.lost_note}</span>}
          </p>
        )}
        {lead.status === "won" && (
          <p className="rounded-lg border border-success/30 bg-success/10 px-3 py-2 text-sm text-success">
            Won{lead.deal_value != null && <> · ₹{Number(lead.deal_value).toLocaleString("en-IN")}</>}
          </p>
        )}
      </Card>

      <div className="grid gap-4 lg:grid-cols-[minmax(0,1fr)_minmax(0,22rem)]">
        <div className="space-y-4">
          <PitchPanel
            key={lead.id}
            lead={lead}
            onSent={() => setLogging("whatsapp")}
            attempts={compliance?.recent_attempts}
            dnc={compliance === undefined ? undefined : !!compliance?.dnc}
          />

          <Card className="gap-4 p-4">
            <h2 className="text-base font-semibold">Contact</h2>
            {shop?.phone && (
              <InfoRow icon={Phone} label="Phone">
                {formatPhone(shop.phone)}
              </InfoRow>
            )}
            {shop?.website && (
              <InfoRow icon={Globe} label="Website">
                <a
                  href={shop.website.startsWith("http") ? shop.website : `https://${shop.website}`}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="break-all text-primary hover:underline"
                >
                  {shop.website}
                </a>
              </InfoRow>
            )}
            {shop?.address && (
              <InfoRow icon={MapPin} label="Address">
                {shop.address}
              </InfoRow>
            )}
            {shop?.rating != null && (
              <InfoRow icon={Star} label="Google rating">
                {shop.rating} / 5.0 <span className="font-normal text-muted-foreground">({shop.review_count} reviews)</span>
              </InfoRow>
            )}
            {shop?.is_active === false && (
              <InfoRow icon={Clock} label="Business status">
                Closed / inactive
              </InfoRow>
            )}
            <InfoRow icon={Calendar} label="Source">
              <SourceLine lead={lead} compliance={compliance} />
            </InfoRow>
            {shop && (
              <div className="flex flex-wrap items-center gap-2">
                <Button asChild variant="outline" size="sm">
                  <a
                    href={googleMapsUrl({ ...shop, place_id: shop.place_id ?? lead.place_id })}
                    target="_blank"
                    rel="noopener noreferrer"
                    data-testid="maps-link"
                  >
                    <ExternalLink className="size-3.5" /> Open in Google Maps
                  </a>
                </Button>
                {isAdmin && <ForgetBusiness leadId={lead.id} name={name} />}
              </div>
            )}
          </Card>

          <Card className="gap-3 p-4">
            <h2 className="flex items-center gap-2 text-base font-semibold">
              <Flame className="size-4 text-primary" /> Why this score
            </h2>
            <ul className="flex flex-wrap gap-1.5">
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
            {lead.reasoning && <p className="text-sm leading-relaxed">{lead.reasoning}</p>}
          </Card>

          <Card className="p-4">
            <LeadTagsEditor leadId={lead.id} tags={lead.tags ?? []} assignedTo={lead.assigned_to} />
          </Card>
        </div>

        <Card className="h-fit gap-3 p-4" data-testid="activity">
          <h2 className="text-base font-semibold">History</h2>
          <LeadActivity leadId={lead.id} />
        </Card>
      </div>

      {/* Phones: actions stay within thumb reach, above the bottom nav. */}
      <div className="fixed inset-x-0 bottom-[calc(3.5rem+env(safe-area-inset-bottom))] z-30 border-t bg-card/95 p-2 backdrop-blur md:hidden">
        <Actions lead={lead} compliance={compliance} onLog={setLogging} />
      </div>

      {logging && <OutcomeDialog lead={lead} initialChannel={logging} onClose={closeLog} />}
      {dialog}
    </div>
  );
}

export default function LeadPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = use(params);
  const { data: lead, isLoading, isError, refetch } = useLead(id);

  if (isLoading) {
    return (
      <div className="mx-auto max-w-5xl space-y-4" aria-label="Loading lead">
        <Skeleton className="h-40 w-full" />
        <Skeleton className="h-64 w-full" />
      </div>
    );
  }
  if (!lead) {
    return (
      <div className="py-14 text-center">
        <p className="text-sm font-medium">{isError ? "Couldn't load this lead" : "Lead not found"}</p>
        <p className="mt-1 text-xs text-muted-foreground">
          {isError ? "Check your connection and try again." : "It may have been removed, or it belongs to a teammate."}
        </p>
        <div className="mt-4 flex items-center justify-center gap-3">
          {isError && <Button onClick={() => refetch()}>Retry</Button>}
          <BackLink />
        </div>
      </div>
    );
  }
  return <LeadView key={lead.id} lead={lead} />;
}
