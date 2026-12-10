"use client";

import { useEffect } from "react";
import { Button } from "@/components/ui/button";
import { reportError } from "@/lib/sentry";

/** Error boundary for dashboard pages: keeps the sidebar/topbar and offers a retry. */
export default function DashboardError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  useEffect(() => {
    reportError(error);
  }, [error]);

  return (
    <div className="flex items-center justify-center h-full p-8">
      <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-8 max-w-md w-full text-center">
        <h2 className="text-lg font-semibold mb-2">
          This page ran into a problem
        </h2>
        <p className="text-sm text-muted-foreground mb-5">
          Your data is safe. Try again, and if it keeps happening, reload the page.
        </p>
        <Button onClick={() => reset()}>Try again</Button>
      </div>
    </div>
  );
}
