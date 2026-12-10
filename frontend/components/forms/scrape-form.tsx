"use client";

import { useEffect, useState } from "react";
import { useForm, useWatch } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { z } from "zod";
import { Search } from "lucide-react";
import { useKanbanStore } from "@/store/kanban-store";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useCallback } from "react";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { describeProgress, useCitySuggestions, useScrapeProgress } from "@/lib/scrapes/schedules";

/**
 * Scraper Trigger Form — Zod-validated admin form
 * Source: 07-Forms-and-Validation.md
 *
 * City: non-empty string
 * Niche: selected from predefined enum list
 */

const NICHES = [
  "restaurants",
  "salons",
  "gyms",
  "dental clinics",
  "real estate agents",
  "plumbers",
  "electricians",
  "auto repair",
  "pet stores",
  "photography studios",
  "tutoring centers",
  "yoga studios",
  "bakeries",
  "laundry services",
  "car wash",
] as const;

const TARGETS = ["10", "20", "40", "60"] as const;

const scrapeSchema = z.object({
  city: z.string().trim().min(1, "City is required"),
  niche: z.enum(NICHES, { message: "Please select a niche" }),
  target: z.enum(TARGETS),
});

/** SerpApi pages a run may use for a target (mirrors backend max_pages_for). */
const maxSearchesFor = (target: number) =>
  Math.max(1, Math.min(Math.ceil(target / 20) * 2, 8));

type Usage = { serpapi_month_used?: number; serpapi_month_limit?: number };

type ScrapeFormData = z.infer<typeof scrapeSchema>;

export function ScrapeForm() {
  const { scrapeModalOpen, closeScrapeModal, setActiveRunId } = useKanbanStore();
  const queryClient = useQueryClient();
  const [isLoading, setIsLoading] = useState(false);
  const [result, setResult] = useState<{ status: string; message: string } | null>(null);

  const {
    register,
    handleSubmit,
    reset,
    control,
    formState: { errors },
  } = useForm<ScrapeFormData>({
    resolver: zodResolver(scrapeSchema),
    defaultValues: { target: "20" },
  });

  // Monthly SerpApi budget (each Google Maps page = 1 search).
  const { data: usage } = useQuery<Usage>({
    queryKey: ["api-usage"],
    enabled: scrapeModalOpen,
    queryFn: async () => {
      const res = await fetch("/api/usage");
      if (!res.ok) throw new Error("usage unavailable");
      return res.json();
    },
  });
  const searchLimit = usage?.serpapi_month_limit;
  const searchesLeft =
    searchLimit != null ? Math.max(0, searchLimit - (usage?.serpapi_month_used ?? 0)) : null;
  const target = Number(useWatch({ control, name: "target" }) || 20);
  const cityValue = useWatch({ control, name: "city" }) || "";
  const nicheValue = useWatch({ control, name: "niche" }) || "";
  // Known cities, so the same place isn't typed three ways; and how much of
  // this city + niche is still unsearched.
  const { data: cities = [] } = useCitySuggestions(scrapeModalOpen);
  const [debouncedCity, setDebouncedCity] = useState("");
  useEffect(() => {
    const t = setTimeout(() => setDebouncedCity(cityValue), 400);
    return () => clearTimeout(t);
  }, [cityValue]);
  const { data: progress } = useScrapeProgress(debouncedCity, nicheValue, scrapeModalOpen);
  const progressLine =
    debouncedCity.trim() && nicheValue ? describeProgress(progress, debouncedCity, nicheValue) : null;
  const noSearchesLeft = searchesLeft === 0;

  const handleClose = useCallback(() => {
    closeScrapeModal();
    reset();
    setResult(null);
  }, [closeScrapeModal, reset]);

  async function onSubmit(data: ScrapeFormData) {
    setIsLoading(true);
    setResult(null);

    try {
      const response = await fetch("/api/scrape", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ...data, target: Number(data.target) }),
      });

      const body = await response.json();

      if (response.status === 429) {
        setResult({ status: "error", message: body.detail || "Quota exceeded" });
      } else if (response.ok) {
        // Hand off to the full-screen progress overlay: track the new run and
        // close the form (the pipeline keeps running server-side regardless).
        queryClient.invalidateQueries({ queryKey: ["pipeline_runs"] });
        queryClient.invalidateQueries({ queryKey: ["api-usage"] });
        if (body.run_id) setActiveRunId(body.run_id);
        handleClose();
        return;
      } else {
        throw new Error(body.detail || "Failed to trigger scrape");
      }
    } catch (err) {
      setResult({
        status: "error",
        message: err instanceof Error ? err.message : "Connection failed",
      });
    } finally {
      setIsLoading(false);
    }
  }

  const field = "w-full rounded-md border border-input bg-background px-3 py-2 text-sm shadow-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40";

  return (
    <Dialog open={scrapeModalOpen} onOpenChange={(o) => !o && handleClose()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2">
            <Search className="size-5 text-primary" />
            New scrape
          </DialogTitle>
          <DialogDescription>Find local businesses that are not in your CRM yet.</DialogDescription>
        </DialogHeader>

        <form onSubmit={handleSubmit(onSubmit)} className="space-y-4">
          <div className="space-y-1.5">
            <Label htmlFor="scrape-city">City</Label>
            <Input
              id="scrape-city"
              type="text"
              list="scrape-city-options"
              autoComplete="off"
              placeholder="e.g. Kochi, Mumbai, Bangalore"
              {...register("city")}
            />
            <datalist id="scrape-city-options">
              {cities.map((c) => (
                <option key={c.city} value={c.city}>
                  {c.leads ? `${c.leads} leads` : undefined}
                </option>
              ))}
            </datalist>
            {errors.city && <p className="text-xs text-destructive">{errors.city.message}</p>}
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="scrape-niche">Business niche</Label>
            <select id="scrape-niche" className={field} {...register("niche")}>
              <option value="">Select a niche…</option>
              {NICHES.map((niche) => (
                <option key={niche} value={niche}>
                  {niche.charAt(0).toUpperCase() + niche.slice(1)}
                </option>
              ))}
            </select>
            {errors.niche && <p className="text-xs text-destructive">{errors.niche.message}</p>}
            {progressLine && (
              <p className="text-xs text-muted-foreground" data-testid="scrape-progress-line" aria-live="polite">
                {progressLine}
              </p>
            )}
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="scrape-target">New leads wanted</Label>
            <select id="scrape-target" className={field} {...register("target")}>
              {TARGETS.map((t) => (
                <option key={t} value={t}>
                  {t} new businesses
                </option>
              ))}
            </select>
            <p className="text-xs text-muted-foreground">
              Only businesses not already in the CRM, rejected or on the DNC list are added. Each run continues where
              the last one stopped.
            </p>
          </div>

          <p
            data-testid="serpapi-budget"
            className={`rounded-lg border px-3 py-2 text-xs ${
              noSearchesLeft
                ? "border-destructive/30 bg-destructive/10 text-destructive"
                : "bg-muted/50 text-muted-foreground"
            }`}
          >
            {searchesLeft == null
              ? `This run uses up to ${maxSearchesFor(target)} Google Maps searches.`
              : noSearchesLeft
                ? `No Google Maps searches left this month (${searchLimit} used). The budget resets on the 1st.`
                : `${searchesLeft} of ${searchLimit} Google Maps searches left this month · this run uses up to ${maxSearchesFor(target)}.`}
          </p>

          {result && (
            <div
              role="alert"
              className={`rounded-lg border p-3 text-sm ${
                result.status === "success"
                  ? "border-success/30 bg-success/10 text-success"
                  : "border-destructive/30 bg-destructive/10 text-destructive"
              }`}
            >
              {result.message}
            </div>
          )}

          <Button type="submit" disabled={isLoading || noSearchesLeft} className="w-full">
            {isLoading ? (
              <>
                <Spinner className="text-primary-foreground" />
                Starting…
              </>
            ) : (
              <>
                <Search className="size-4" />
                Start scraping
              </>
            )}
          </Button>
        </form>
      </DialogContent>
    </Dialog>
  );
}
