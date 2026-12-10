"use client";

import { useState } from "react";
import { MapPinCheck } from "lucide-react";
import { toast } from "sonner";
import { OutcomeDialog } from "@/components/leads/outcome-dialog";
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
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";
import { announceClaim } from "@/lib/leads/mutations";
import type { Lead } from "@/lib/leads/types";
import { createClient } from "@/lib/supabase/client";
import { useRefreshVisits } from "@/lib/visits/data";
import { formatDistance } from "@/lib/visits/geo";

interface CheckInResult {
  distance_m: number | null;
  verified: boolean;
  repeat: boolean;
}

function currentPosition() {
  return new Promise<GeolocationPosition>((resolve, reject) => {
    if (!("geolocation" in navigator)) {
      reject({ code: 2, message: "This device can't share its location." });
      return;
    }
    navigator.geolocation.getCurrentPosition(resolve, reject, {
      enableHighAccuracy: true,
      timeout: 15000,
      maximumAge: 0, // always a fresh fix: a reading from a minute ago may be the previous shop
    });
  });
}

type Problem = "denied" | "unavailable";

/**
 * Check in at a shop: read the phone's location, record how far it is from the
 * shop, then open the visit outcome form. Without location the visit can still
 * be logged, just not verified.
 */
export function useCheckIn(lead: Lead) {
  const refresh = useRefreshVisits();
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<Problem | null>(null);
  const [logging, setLogging] = useState(false);

  async function checkIn() {
    if (busy) return;
    setBusy(true);
    let pos: GeolocationPosition;
    try {
      pos = await currentPosition();
    } catch (e) {
      setBusy(false);
      setProblem((e as GeolocationPositionError)?.code === 1 ? "denied" : "unavailable");
      return;
    }
    try {
      const { data, error } = await createClient().rpc("check_in_visit", {
        p_lead: lead.id,
        p_lat: pos.coords.latitude,
        p_lng: pos.coords.longitude,
        p_accuracy_m: pos.coords.accuracy,
      });
      if (error) throw new Error(error.message);
      const r = data as CheckInResult;
      const away = formatDistance(r.distance_m);
      if (r.repeat) toast.info("You're already checked in here.");
      else if (r.verified) toast.success(`Checked in${away ? ` · ${away} from the shop` : ""}.`);
      else if (r.distance_m != null)
        toast.warning(`Checked in, but you're ${away} from the shop's map pin.`, { duration: 6000 });
      else toast.success("Checked in. This shop has no map location to compare with.");
      if (!lead.assigned_to && !r.repeat) announceClaim();
      void refresh();
      setLogging(true);
    } catch (e) {
      toast.error((e as Error).message);
    } finally {
      setBusy(false);
    }
  }

  const dialogs = (
    <>
      <AlertDialog open={problem !== null} onOpenChange={(o) => !o && setProblem(null)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>
              {problem === "denied" ? "Location is turned off for CityPulse" : "Couldn't find your location"}
            </AlertDialogTitle>
            <AlertDialogDescription>
              {problem === "denied"
                ? "To verify visits, allow location for CityPulse in your phone's settings (or the browser's site settings), then check in again."
                : "Move outdoors or turn on precise location, then try again."}{" "}
              You can still log this visit without a location; it won&apos;t count as verified.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancel</AlertDialogCancel>
            <AlertDialogAction
              onClick={() => {
                setProblem(null);
                setLogging(true);
              }}
            >
              Log visit without location
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
      {logging && <OutcomeDialog lead={lead} initialChannel="visit" onClose={() => setLogging(false)} />}
    </>
  );

  return { checkIn, busy, dialogs };
}

/**
 * `visited` shows the stop as done (it stays mounted, so the outcome form that
 * opens right after checking in isn't closed when the plan refreshes).
 */
export function CheckInButton({
  lead,
  size = "sm",
  variant = "default",
  visited = false,
  className,
}: {
  lead: Lead;
  size?: "sm" | "default";
  variant?: "default" | "outline" | "secondary";
  visited?: boolean;
  className?: string;
}) {
  const { checkIn, busy, dialogs } = useCheckIn(lead);
  return (
    <>
      {visited ? (
        <span className="inline-flex h-8 items-center gap-1.5 rounded-md px-2 text-sm font-medium text-emerald-700 dark:text-emerald-400">
          <MapPinCheck className="size-3.5" /> Visited
        </span>
      ) : (
        <Button size={size} variant={variant} className={className} onClick={() => void checkIn()} disabled={busy}>
          {busy ? <Spinner className="size-3.5" /> : <MapPinCheck className="size-3.5" />}
          {busy ? "Finding you…" : "Check in"}
        </Button>
      )}
      {dialogs}
    </>
  );
}
