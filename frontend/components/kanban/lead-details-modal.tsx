"use client";

import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { format } from "date-fns";
import {
  Calendar,
  Clock,
  ExternalLink,
  Flame,
  Globe,
  MapPin,
  Phone,
  Sparkles,
  Star,
} from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import { useKanbanStore } from "@/store/kanban-store";
import { cn, formatPhone, getHeatScoreClass } from "@/lib/utils";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { Skeleton } from "@/components/ui/skeleton";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { ShopAvatar, googleMapsUrl } from "@/components/leads/shop-avatar";
import { LeadActivity } from "./lead-activity";
import { LeadTagsEditor } from "./lead-tags-editor";

function InfoRow({ icon: Icon, label, children }: { icon: typeof Phone; label: string; children: React.ReactNode }) {
  return (
    <div className="flex items-start gap-3">
      <Icon className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
      <div className="min-w-0">
        <p className="text-xs text-muted-foreground">{label}</p>
        <div className="text-sm font-medium text-foreground">{children}</div>
      </div>
    </div>
  );
}

/** Lead details as a right-hand drawer (full screen on phones). */
export function LeadDetailsModal() {
  const { leadDetailId, closeLeadDetail, openPitchModal } = useKanbanStore();
  // Tab choice is remembered per lead, so every newly opened lead starts on Details.
  const [tabState, setTabState] = useState<{ id: string | null; tab: string }>({ id: null, tab: "details" });
  const tab = tabState.id === leadDetailId ? tabState.tab : "details";

  const { data: lead, isLoading, isError } = useQuery({
    queryKey: ["lead-details", leadDetailId],
    queryFn: async () => {
      if (!leadDetailId) return null;
      const { data, error } = await createClient()
        .from("crm_leads")
        .select(`*, cleaned_shops (*)`)
        .eq("id", leadDetailId)
        .single();
      if (error) throw error;
      return data;
    },
    enabled: !!leadDetailId,
  });

  const shop = lead?.cleaned_shops;
  const name = shop?.shop_name || "Unknown Business";

  return (
    <Sheet open={!!leadDetailId} onOpenChange={(o) => !o && closeLeadDetail()}>
      <SheetContent side="right" className="flex w-full flex-col gap-0 p-0 sm:max-w-xl" aria-label="Lead details">
        <SheetHeader className="border-b px-5 py-4 pr-12">
          <SheetTitle className="truncate text-base">{lead ? name : "Lead details"}</SheetTitle>
          <SheetDescription className="sr-only">Contact details, notes and history for this lead</SheetDescription>
        </SheetHeader>

        <Tabs
          value={tab}
          onValueChange={(t) => setTabState({ id: leadDetailId, tab: t })}
          className="flex min-h-0 flex-1 flex-col gap-0"
        >
          <TabsList className="mx-5 mt-3 w-fit">
            <TabsTrigger value="details">Details</TabsTrigger>
            <TabsTrigger value="activity">Activity</TabsTrigger>
          </TabsList>

          <TabsContent value="activity" className="min-h-0 flex-1 overflow-y-auto px-5 py-4">
            {leadDetailId && <LeadActivity leadId={leadDetailId} />}
          </TabsContent>

          <TabsContent value="details" className="min-h-0 flex-1 overflow-y-auto px-5 py-4">
            {isLoading ? (
              <div className="space-y-4">
                <Skeleton className="h-44 w-full rounded-xl" />
                <Skeleton className="h-6 w-2/3" />
                <Skeleton className="h-24 w-full" />
              </div>
            ) : !lead ? (
              <p className="p-8 text-center text-sm text-muted-foreground">
                {isError ? "Couldn't load this lead. Close and try again." : "Lead not found."}
              </p>
            ) : (
              <div className="space-y-5">
                <ShopAvatar
                  name={name}
                  thumbnailUrl={shop?.thumbnail_url}
                  serpapiThumbnail={shop?.serpapi_thumbnail}
                  colorKey={shop?.niche}
                  variant="banner"
                  className="h-44 w-full rounded-xl"
                />

                <div className="space-y-3">
                  <div className="flex flex-wrap items-center gap-2 text-sm">
                    <span
                      className={cn(
                        "inline-flex items-center gap-1 rounded-md px-2 py-1 text-xs font-semibold",
                        getHeatScoreClass(lead.heat_score)
                      )}
                    >
                      <Flame className="size-3.5" /> Heat {lead.heat_score}
                    </span>
                    <Badge variant="secondary" className="capitalize">
                      {lead.status}
                    </Badge>
                    <span className="inline-flex items-center gap-1 text-xs text-muted-foreground">
                      <Calendar className="size-3.5" /> Added {format(new Date(lead.created_at), "MMM d, yyyy")}
                    </span>
                  </div>

                  <div className="flex flex-wrap gap-2">
                    {shop?.phone && (
                      <Button asChild size="sm">
                        <a href={`tel:${shop.phone.replace(/[^\d+]/g, "")}`}>
                          <Phone className="size-3.5" /> Call
                        </a>
                      </Button>
                    )}
                    <Button variant="secondary" size="sm" onClick={() => openPitchModal(lead.id)}>
                      <Sparkles className="size-3.5" /> AI pitch
                    </Button>
                    {shop && (
                      <Button asChild variant="outline" size="sm" data-testid="maps-link-btn">
                        <a
                          href={googleMapsUrl({ ...shop, place_id: shop.place_id ?? lead.place_id })}
                          target="_blank"
                          rel="noopener noreferrer"
                          data-testid="maps-link"
                        >
                          <ExternalLink className="size-3.5" /> Open in Google Maps
                        </a>
                      </Button>
                    )}
                  </div>
                </div>

                <LeadTagsEditor leadId={lead.id} tags={lead.tags ?? []} assignedTo={lead.assigned_to ?? null} />

                {lead.reasoning && (
                  <div className="rounded-lg border border-primary/20 bg-primary/5 p-4">
                    <h3 className="mb-1.5 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wider text-primary">
                      <Flame className="size-3.5" /> Why this score
                    </h3>
                    <p className="text-sm leading-relaxed text-foreground">{lead.reasoning}</p>
                  </div>
                )}

                <div className="space-y-4 rounded-lg border p-4">
                  <h3 className="text-sm font-semibold">Contact</h3>
                  {shop?.phone && (
                    <InfoRow icon={Phone} label="Phone">
                      <a href={`tel:${shop.phone.replace(/[^\d+]/g, "")}`} className="hover:text-primary">
                        {formatPhone(shop.phone)}
                      </a>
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
                  {!shop?.phone && !shop?.website && !shop?.address && (
                    <p className="text-sm text-muted-foreground">No contact details were found for this business.</p>
                  )}
                </div>

                <div className="space-y-4 rounded-lg border p-4">
                  <h3 className="text-sm font-semibold">Reputation</h3>
                  {shop?.rating != null && (
                    <InfoRow icon={Star} label="Google rating">
                      {shop.rating} / 5.0{" "}
                      <span className="font-normal text-muted-foreground">({shop.review_count} reviews)</span>
                    </InfoRow>
                  )}
                  {shop && (
                    <InfoRow icon={Clock} label="Business status">
                      {shop.is_active ? "Operating" : "Closed / inactive"}
                    </InfoRow>
                  )}
                </div>
              </div>
            )}
          </TabsContent>
        </Tabs>
      </SheetContent>
    </Sheet>
  );
}
