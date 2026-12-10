"use client";

import { useEffect } from "react";
import { registerServiceWorker } from "@/lib/push";
// Imported here so the install prompt is caught on every page, however early it fires.
import "@/lib/hooks/use-install";

/** Registers the service worker once the page has loaded (never blocks first paint). */
export function ServiceWorkerRegister() {
  useEffect(() => {
    const run = () => void registerServiceWorker().catch(() => {});
    if (document.readyState === "complete") run();
    else window.addEventListener("load", run, { once: true });
    return () => window.removeEventListener("load", run);
  }, []);
  return null;
}
