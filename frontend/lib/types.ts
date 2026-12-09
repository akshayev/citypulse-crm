/**
 * CityPulse CRM — Lead Types
 * Shared type definitions for the CRM frontend.
 */

export type { Lead, LeadShop, LeadStatus } from "@/lib/leads/types";

export interface DailyApiUsage {
  date: string;
  gemini_calls: number;
  scraper_runs: number;
  gemini_limit: number;
  scraper_limit: number;
}

export interface DncEntry {
  id: string;
  phone: string | null;
  website_domain: string | null;
  reason: string | null;
  blocked_at: string;
}
