"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { formatDistanceToNow } from "date-fns";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Skeleton } from "@/components/ui/skeleton";
import { Spinner } from "@/components/ui/spinner";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { ShopAvatar } from "@/components/leads/shop-avatar";
import { useLeadCounts, useLeadSearch } from "@/lib/leads/data";
import { formatPhone, cn } from "@/lib/utils";
import { outcomeLabel } from "@/lib/leads/outcomes";
import { STAGES, type LeadStatus } from "@/lib/leads/stages";
import type { Lead, LeadFilters } from "@/lib/leads/types";
import { useLeadFilters } from "@/lib/hooks/use-lead-filters";
import { useIsDesktop } from "@/lib/hooks/use-is-desktop";
import { useKanbanStore } from "@/store/kanban-store";
import { FollowUpText } from "./follow-up-text";
import { HeatChip } from "./heat-chip";
import { LeadsEmpty } from "./leads-empty";
import { QuickContact } from "./quick-contact";
import { StageBadge } from "./stage-badge";

const OWNER = { you: "You", teammate: "Teammate", unassigned: "Unassigned" } as const;

function isFiltered(f: LeadFilters) {
  return !!(f.q || f.statuses.length || f.heatMin || f.tags.length || f.city || f.niche || f.due || f.owner !== "any");
}

/** All / one stage, with live counts. */
function StageTabs({ filters }: { filters: LeadFilters }) {
  const { byStatus, total } = useLeadCounts(filters);
  const setFilters = useKanbanStore((s) => s.setFilters);
  const clearSelection = useKanbanStore((s) => s.clearSelection);
  const active: LeadStatus | "all" = filters.statuses.length === 1 ? filters.statuses[0] : "all";

  const tab = (id: LeadStatus | "all", label: string, count: number) => (
    <button
      key={id}
      role="tab"
      aria-selected={active === id}
      onClick={() => {
        setFilters({ statuses: id === "all" ? [] : [id] });
        clearSelection();
      }}
      className={cn(
        "shrink-0 whitespace-nowrap border-b-2 px-3 py-2 text-sm transition-colors",
        active === id
          ? "border-primary font-medium text-foreground"
          : "border-transparent text-muted-foreground hover:text-foreground"
      )}
    >
      {label} <span className="tabular-nums text-xs text-muted-foreground">{count}</span>
    </button>
  );

  return (
    <div role="tablist" aria-label="Stage" className="mb-3 flex gap-1 overflow-x-auto border-b">
      {tab("all", "All", total)}
      {STAGES.map((s) => tab(s.id, s.label, byStatus[s.id] ?? 0))}
    </div>
  );
}

function LastActivity({ lead }: { lead: Lead }) {
  if (!lead.last_contacted_at) return <span className="text-muted-foreground">Not contacted</span>;
  return (
    <span className="block max-w-56">
      <span className="block truncate">{outcomeLabel(lead.last_outcome) ?? "Contacted"}</span>
      <span className="block text-xs text-muted-foreground">
        {formatDistanceToNow(new Date(lead.last_contacted_at), { addSuffix: true })}
      </span>
    </span>
  );
}

function Rows({ leads }: { leads: Lead[] }) {
  const router = useRouter();
  const selected = useKanbanStore((s) => s.selectedIds);
  const toggle = useKanbanStore((s) => s.toggleSelect);
  const setSelected = useKanbanStore((s) => s.setSelected);
  const allSelected = leads.length > 0 && leads.every((l) => selected.includes(l.id));

  return (
    <div className="overflow-x-auto rounded-xl border bg-card">
      <Table>
        <TableHeader>
          <TableRow>
            <TableHead className="w-10 pl-4">
              <Checkbox
                checked={allSelected}
                onCheckedChange={() => setSelected(allSelected ? [] : leads.map((l) => l.id))}
                aria-label="Select all shown leads"
              />
            </TableHead>
            <TableHead>Business</TableHead>
            <TableHead>Stage</TableHead>
            <TableHead>Heat</TableHead>
            <TableHead>Phone</TableHead>
            <TableHead>Next follow-up</TableHead>
            <TableHead>Last activity</TableHead>
            <TableHead>Owner</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {leads.map((l) => {
            const shop = l.cleaned_shops;
            const name = shop?.shop_name || "Unknown business";
            return (
              <TableRow
                key={l.id}
                data-testid="lead-row"
                data-state={selected.includes(l.id) ? "selected" : undefined}
                className="cursor-pointer"
                onClick={() => router.push(`/dashboard/leads/${l.id}`)}
              >
                <TableCell className="pl-4" onClick={(e) => e.stopPropagation()}>
                  <Checkbox checked={selected.includes(l.id)} onCheckedChange={() => toggle(l.id)} aria-label={`Select ${name}`} />
                </TableCell>
                <TableCell>
                  <div className="flex items-center gap-3">
                    <ShopAvatar
                      name={name}
                      thumbnailUrl={shop?.thumbnail_url}
                      serpapiThumbnail={shop?.serpapi_thumbnail}
                      colorKey={shop?.niche}
                      className="size-9 rounded-lg"
                    />
                    <div className="min-w-0">
                      <Link
                        href={`/dashboard/leads/${l.id}`}
                        onClick={(e) => e.stopPropagation()}
                        className="block max-w-64 truncate font-medium hover:text-primary hover:underline"
                      >
                        {name}
                      </Link>
                      <span className="block max-w-64 truncate text-xs text-muted-foreground">
                        {[shop?.city, shop?.niche].filter(Boolean).join(" · ")}
                      </span>
                    </div>
                  </div>
                </TableCell>
                <TableCell>
                  <StageBadge status={l.status} />
                </TableCell>
                <TableCell>
                  <HeatChip score={l.heat_score} />
                </TableCell>
                <TableCell className="whitespace-nowrap">{shop?.phone ? formatPhone(shop.phone) : "—"}</TableCell>
                <TableCell>
                  <FollowUpText at={l.next_follow_up_at} />
                </TableCell>
                <TableCell>
                  <LastActivity lead={l} />
                </TableCell>
                <TableCell className="text-muted-foreground">{OWNER[l.owner ?? "unassigned"]}</TableCell>
              </TableRow>
            );
          })}
        </TableBody>
      </Table>
    </div>
  );
}

function Cards({ leads }: { leads: Lead[] }) {
  const selected = useKanbanStore((s) => s.selectedIds);
  const toggle = useKanbanStore((s) => s.toggleSelect);
  return (
    <ul className="space-y-2">
      {leads.map((l) => {
        const shop = l.cleaned_shops;
        const name = shop?.shop_name || "Unknown business";
        return (
          <li key={l.id} data-testid="lead-row" className="relative rounded-xl border bg-card p-3">
            <div className="flex items-start gap-3">
              <ShopAvatar
                name={name}
                thumbnailUrl={shop?.thumbnail_url}
                serpapiThumbnail={shop?.serpapi_thumbnail}
                colorKey={shop?.niche}
                className="size-11 rounded-lg"
              />
              <div className="min-w-0 flex-1">
                {/* The stretched link makes the whole card open the lead. */}
                <Link href={`/dashboard/leads/${l.id}`} className="line-clamp-1 text-sm font-semibold after:absolute after:inset-0">
                  {name}
                </Link>
                <p className="truncate text-xs text-muted-foreground">{[shop?.city, shop?.niche].filter(Boolean).join(" · ")}</p>
                <div className="mt-1.5 flex flex-wrap items-center gap-1.5">
                  <StageBadge status={l.status} />
                  <HeatChip score={l.heat_score} />
                </div>
              </div>
              <Checkbox
                className="relative z-10"
                checked={selected.includes(l.id)}
                onCheckedChange={() => toggle(l.id)}
                aria-label={`Select ${name}`}
              />
            </div>
            <div className="mt-2 flex items-center justify-between gap-2">
              <div className="min-w-0 text-xs">
                {l.next_follow_up_at ? (
                  <FollowUpText at={l.next_follow_up_at} />
                ) : (
                  <span className="text-muted-foreground">
                    {outcomeLabel(l.last_outcome) ?? (shop?.phone ? formatPhone(shop.phone) : "No phone")}
                  </span>
                )}
              </div>
              <div className="relative z-10">
                <QuickContact lead={l} />
              </div>
            </div>
          </li>
        );
      })}
    </ul>
  );
}

export function LeadsList() {
  const filters = useLeadFilters();
  const sort = useKanbanStore((s) => s.sortMode);
  const isDesktop = useIsDesktop();
  const { leads, total, isLoading, isError, refetch, hasNextPage, fetchNextPage, isFetchingNextPage } = useLeadSearch(
    filters,
    sort
  );

  return (
    <div>
      <StageTabs filters={filters} />
      {isLoading ? (
        <div className="space-y-2" aria-label="Loading leads">
          {[0, 1, 2, 3, 4].map((i) => (
            <Skeleton key={i} className="h-16 w-full" />
          ))}
        </div>
      ) : isError && leads.length === 0 ? (
        <div className="py-14 text-center">
          <p className="text-sm font-medium">Couldn&apos;t load your leads</p>
          <p className="mt-1 text-xs text-muted-foreground">Check your connection and try again.</p>
          <Button className="mt-4" onClick={() => refetch()}>
            Retry
          </Button>
        </div>
      ) : leads.length === 0 ? (
        <LeadsEmpty filtered={isFiltered(filters)} />
      ) : (
        <>
          {isDesktop ? <Rows leads={leads} /> : <Cards leads={leads} />}
          <div className="flex flex-col items-center gap-2 py-4">
            <p className="text-xs text-muted-foreground" data-testid="showing">
              Showing {leads.length} of {total}
            </p>
            {hasNextPage && (
              <Button variant="outline" onClick={() => fetchNextPage()} disabled={isFetchingNextPage}>
                {isFetchingNextPage && <Spinner className="size-4" />}
                Load more
              </Button>
            )}
          </div>
        </>
      )}
    </div>
  );
}
