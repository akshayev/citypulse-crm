"use client";

import Link from "next/link";
import { FollowUpText } from "@/components/leads/follow-up-text";
import { HeatChip } from "@/components/leads/heat-chip";
import { QuickContact } from "@/components/leads/quick-contact";
import { ShopAvatar } from "@/components/leads/shop-avatar";
import { SnoozeMenu } from "@/components/leads/snooze-menu";
import { StageBadge } from "@/components/leads/stage-badge";
import { useTeamSettings } from "@/lib/analytics/data";
import { attemptsLabel, overContactCap } from "@/lib/compliance";
import { outcomeLabel } from "@/lib/leads/outcomes";
import { cn } from "@/lib/utils";
import type { Lead } from "@/lib/leads/types";

/** One lead in the Today list. The whole row opens it; the buttons sit above. */
export function TodayRow({ lead }: { lead: Lead }) {
  const shop = lead.cleaned_shops;
  const name = shop?.shop_name || "Unknown business";
  const { data: settings } = useTeamSettings();
  const attempts = lead.recent_attempts ?? 0;
  const over = overContactCap(attempts, settings?.contact_cap ?? 3);
  return (
    <li
      data-testid="today-row"
      className="relative flex flex-wrap items-center gap-x-3 gap-y-2 p-3 transition-colors focus-within:bg-accent/50 hover:bg-accent/50"
    >
      <ShopAvatar
        name={name}
        thumbnailUrl={shop?.thumbnail_url}
        serpapiThumbnail={shop?.serpapi_thumbnail}
        colorKey={shop?.niche}
        className="size-10 shrink-0 rounded-lg"
      />
      <div className="min-w-0 flex-1 basis-40">
        <Link
          href={`/dashboard/leads/${lead.id}`}
          data-today-link
          className="block truncate text-sm font-medium after:absolute after:inset-0"
        >
          {name}
        </Link>
        <p className="truncate text-xs text-muted-foreground">
          {[shop?.city, shop?.niche, lead.owner === "teammate" ? `${lead.owner_name || "A teammate"}'s` : null].filter(Boolean).join(" · ")}
        </p>
        <div className="mt-1 flex flex-wrap items-center gap-1.5 text-xs">
          <StageBadge status={lead.status} />
          <HeatChip score={lead.heat_score} />
          {lead.next_follow_up_at && <FollowUpText at={lead.next_follow_up_at} className="text-xs" />}
          {lead.last_outcome && <span className="text-muted-foreground">{outcomeLabel(lead.last_outcome)}</span>}
          {attempts > 0 && (
            <span
              data-testid="attempts-chip"
              className={cn(
                over
                  ? "rounded-full border border-amber-500/40 bg-amber-100 px-1.5 text-amber-900 dark:bg-amber-500/15 dark:text-amber-300"
                  : "text-muted-foreground"
              )}
            >
              {attemptsLabel(attempts, settings?.contact_window_days ?? 7)}
            </span>
          )}
        </div>
      </div>
      <div className="relative z-10 ml-auto flex gap-1.5">
        <QuickContact lead={lead} />
        {lead.status !== "won" && lead.status !== "lost" && <SnoozeMenu lead={lead} />}
      </div>
    </li>
  );
}
