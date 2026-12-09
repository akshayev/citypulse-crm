"use client";

import { useCallback, useSyncExternalStore } from "react";

const listeners = new Set<() => void>();

/** A boolean saved in localStorage (SSR-safe, no effect-driven state). */
export function useLocalFlag(key: string, defaultValue = false) {
  const subscribe = useCallback((cb: () => void) => {
    listeners.add(cb);
    window.addEventListener("storage", cb);
    return () => {
      listeners.delete(cb);
      window.removeEventListener("storage", cb);
    };
  }, []);
  const value = useSyncExternalStore(
    subscribe,
    () => {
      const v = window.localStorage.getItem(key);
      return v === null ? defaultValue : v === "1";
    },
    () => defaultValue
  );
  const set = useCallback(
    (next: boolean) => {
      window.localStorage.setItem(key, next ? "1" : "0");
      listeners.forEach((l) => l());
    },
    [key]
  );
  return [value, set] as const;
}
