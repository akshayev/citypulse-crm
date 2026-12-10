import type { LeadStatus } from "./stages";

export type { LeadStatus };

export interface LeadShop {
  shop_name: string;
  phone: string | null;
  website: string | null;
  address: string | null;
  city: string | null;
  niche?: string | null;
  rating: number | null;
  review_count: number;
  thumbnail_url?: string | null;
  serpapi_thumbnail?: string | null;
  data_cid?: string | null;
  /** Postgres point as text: "(lat,lng)". */
  lat_lng?: string | null;
  place_id?: string | null;
  is_active?: boolean;
  /** Where the business was first found (Phase 9). */
  source?: "google_maps" | "google_maps_browser" | "duplicate_review" | "manual" | null;
  first_seen_at?: string | null;
}

export interface Lead {
  id: string;
  place_id: string;
  heat_score: number;
  reasoning: string | null;
  status: LeadStatus;
  assigned_to: string | null;
  pitch_script: string | null;
  tags: string[] | null;
  created_at: string;
  updated_at: string;
  next_follow_up_at: string | null;
  last_contacted_at: string | null;
  last_outcome: string | null;
  lost_reason: string | null;
  lost_note: string | null;
  deal_value: number | null;
  closed_at: string | null;
  /** Set by search_leads. */
  owner?: "you" | "teammate" | "unassigned";
  /** Set by search_leads: the owner's name, when they have one. */
  owner_name?: string | null;
  assigned_at?: string | null;
  assigned_via?: "auto" | "admin" | "claim" | null;
  /** Set by search_leads / today_queue: calls + WhatsApp in the team's window. */
  recent_attempts?: number;
  /** Set by search_leads / today_queue: the business is on Do-Not-Contact. */
  dnc?: boolean;
  /** Set when retention blanked a lead lost over a year ago. */
  anonymised_at?: string | null;
  cleaned_shops: LeadShop | null;
}

export type DueFilter = "" | "overdue" | "today" | "week" | "none";
/** any | me | unassigned, or a teammate's id (admins). */
export type OwnerFilter = "any" | "me" | "unassigned" | (string & {});
export type SortMode = "newest" | "oldest" | "hottest" | "follow_up" | "last_contacted";

export interface LeadFilters {
  q: string;
  statuses: LeadStatus[];
  heatMin: number;
  tags: string[];
  city: string;
  niche: string;
  due: DueFilter;
  owner: OwnerFilter;
}
