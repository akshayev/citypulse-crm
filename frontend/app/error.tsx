"use client";

import { useEffect } from "react";
import { Button } from "@/components/ui/button";

/**
 * Global error boundary — catches uncaught render/runtime errors in any route
 * segment so a single component failure can't white-screen the whole app.
 */
export default function ErrorBoundary({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  useEffect(() => {
    // Replace with Sentry capture in Phase B3.
    console.error("Unhandled app error:", error);
  }, [error]);

  return (
    <main className="flex min-h-dvh items-center justify-center bg-muted/30 p-6">
      <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-10 max-w-md w-full text-center animate-fade-in">
        <h1 className="text-2xl font-semibold tracking-tight mb-2">
          Something went wrong
        </h1>
        <p className="text-sm text-muted-foreground mb-6">
          An unexpected error occurred. You can try again or head back to the
          dashboard.
        </p>
        <div className="flex gap-3 justify-center">
          <Button onClick={() => reset()}>Try again</Button>
          <Button asChild variant="outline">
            <a href="/dashboard">Go to dashboard</a>
          </Button>
        </div>
      </div>
    </main>
  );
}
