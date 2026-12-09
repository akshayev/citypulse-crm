"use client";

import { useEffect } from "react";

/** Error boundary for dashboard pages: keeps the sidebar/topbar and offers a retry. */
export default function DashboardError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  useEffect(() => {
    console.error("Dashboard error:", error);
  }, [error]);

  return (
    <div className="flex items-center justify-center h-full p-8">
      <div className="glass-card p-8 max-w-md w-full text-center">
        <h2 className="text-lg font-bold text-text-primary mb-2">
          This page ran into a problem
        </h2>
        <p className="text-sm text-text-secondary mb-5">
          Your data is safe. Try again, and if it keeps happening, reload the page.
        </p>
        <button onClick={() => reset()} className="btn-primary text-sm">
          Try again
        </button>
      </div>
    </div>
  );
}
