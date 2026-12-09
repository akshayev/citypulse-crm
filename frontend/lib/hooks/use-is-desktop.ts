"use client";

import { useSyncExternalStore } from "react";

const QUERY = "(min-width: 768px)";

/** True at the `md` breakpoint and up. False during SSR so phones never start a drag. */
export function useIsDesktop(): boolean {
  return useSyncExternalStore(
    (cb) => {
      const m = window.matchMedia(QUERY);
      m.addEventListener("change", cb);
      return () => m.removeEventListener("change", cb);
    },
    () => window.matchMedia(QUERY).matches,
    () => false
  );
}
