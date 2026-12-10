"use client";

import { useEffect } from "react";
import { reportError } from "@/lib/sentry";

/**
 * Last resort: the root layout itself failed. It draws its own document without
 * the app's styles, so it uses plain inline styles that follow the device theme.
 */
export default function GlobalError({ error, reset }: { error: Error & { digest?: string }; reset: () => void }) {
  useEffect(() => {
    reportError(error);
  }, [error]);

  return (
    <html lang="en">
      <body
        style={{
          colorScheme: "light dark",
          background: "Canvas",
          color: "CanvasText",
          fontFamily: "system-ui, sans-serif",
          display: "grid",
          placeItems: "center",
          minHeight: "100dvh",
          margin: 0,
          padding: 24,
          textAlign: "center",
        }}
      >
        <title>Something went wrong · CityPulse</title>
        <main>
          <h1 style={{ fontSize: 22 }}>Something went wrong</h1>
          <p style={{ maxWidth: 360 }}>CityPulse couldn&apos;t load this screen. Your data is safe.</p>
          <button type="button" onClick={() => reset()} style={{ font: "inherit", padding: "8px 16px", marginTop: 8 }}>
            Try again
          </button>
        </main>
      </body>
    </html>
  );
}
