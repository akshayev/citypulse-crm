"use client";

import { useCallback, useSyncExternalStore } from "react";

/**
 * Installing CityPulse as an app (no browser bar).
 * - Android / desktop Chrome and Edge: the browser offers an install prompt
 *   (`beforeinstallprompt`), kept here so a button can show it later.
 * - iPhone / iPad: there is no prompt; people use Share → Add to Home Screen.
 */

interface InstallPromptEvent extends Event {
  prompt: () => Promise<void>;
  userChoice: Promise<{ outcome: "accepted" | "dismissed" }>;
}

let deferred: InstallPromptEvent | null = null;
let installedNow = false;
const listeners = new Set<() => void>();
const emit = () => listeners.forEach((l) => l());

if (typeof window !== "undefined") {
  window.addEventListener("beforeinstallprompt", (e) => {
    e.preventDefault(); // we show our own button instead of the mini-infobar
    deferred = e as InstallPromptEvent;
    emit();
  });
  window.addEventListener("appinstalled", () => {
    deferred = null;
    installedNow = true;
    emit();
  });
}

export type InstallState =
  | "installed" // running as the installed app
  | "promptable" // the browser can install it with one tap
  | "ios" // iPhone/iPad browser: Share → Add to Home Screen
  | "manual" // other browsers: use the browser menu
  | "unknown"; // before the page has loaded

function isStandalone() {
  return (
    window.matchMedia("(display-mode: standalone)").matches ||
    (navigator as Navigator & { standalone?: boolean }).standalone === true
  );
}

function isIos() {
  const ua = navigator.userAgent;
  return /iPad|iPhone|iPod/.test(ua) || (ua.includes("Macintosh") && navigator.maxTouchPoints > 1);
}

function snapshot(): InstallState {
  if (installedNow || isStandalone()) return "installed";
  if (deferred) return "promptable";
  return isIos() ? "ios" : "manual";
}

function subscribe(cb: () => void) {
  listeners.add(cb);
  const mq = window.matchMedia("(display-mode: standalone)");
  mq.addEventListener("change", cb);
  return () => {
    listeners.delete(cb);
    mq.removeEventListener("change", cb);
  };
}

export function useInstall() {
  const state = useSyncExternalStore(subscribe, snapshot, () => "unknown" as InstallState);
  const install = useCallback(async () => {
    if (!deferred) return false;
    const e = deferred;
    await e.prompt();
    const { outcome } = await e.userChoice;
    deferred = null;
    emit();
    return outcome === "accepted";
  }, []);
  return { state, install };
}
