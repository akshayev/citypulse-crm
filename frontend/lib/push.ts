/**
 * Web push on this device: register the service worker, subscribe, and tell the
 * database where to send reminders.
 */

import { createClient } from "@/lib/supabase/client";

const PUBLIC_KEY = process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY ?? "";
/** Remembers that the user turned reminders on, so a rotated subscription is renewed. */
const ON_FLAG = "citypulse-push";

export type PushSupport = "supported" | "denied" | "needs-install" | "unsupported" | "not-configured";

export function pushSupport(): PushSupport {
  if (typeof window === "undefined") return "unsupported";
  const ios = /iPad|iPhone|iPod/.test(navigator.userAgent);
  const installed =
    window.matchMedia("(display-mode: standalone)").matches ||
    (navigator as Navigator & { standalone?: boolean }).standalone === true;
  // iPhones only allow notifications for apps added to the Home Screen.
  if (ios && !installed) return "needs-install";
  if (!("serviceWorker" in navigator) || !("PushManager" in window) || !("Notification" in window)) {
    return "unsupported";
  }
  if (!PUBLIC_KEY) return "not-configured";
  return Notification.permission === "denied" ? "denied" : "supported";
}

function keyBytes(base64url: string) {
  const padded = (base64url + "=".repeat((4 - (base64url.length % 4)) % 4)).replace(/-/g, "+").replace(/_/g, "/");
  return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0));
}

async function currentSubscription() {
  const registration = await navigator.serviceWorker.getRegistration("/");
  return (await registration?.pushManager.getSubscription()) ?? null;
}

/**
 * Registers the app's service worker. Done on every visit (it makes the app
 * installable and gives the offline screen), and again before subscribing.
 * In development the worker skips its static-file cache, so edits show at once.
 */
export async function registerServiceWorker() {
  if (typeof navigator === "undefined" || !("serviceWorker" in navigator)) return null;
  const url = process.env.NODE_ENV === "production" ? "/sw.js" : "/sw.js?dev=1";
  return navigator.serviceWorker.register(url, { scope: "/", updateViaCache: "none" });
}

async function subscribe() {
  await registerServiceWorker();
  const registration = await navigator.serviceWorker.ready;
  return (
    (await registration.pushManager.getSubscription()) ??
    (await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(PUBLIC_KEY) }))
  );
}

async function save(subscription: PushSubscription) {
  const { keys } = subscription.toJSON();
  const { error } = await createClient().rpc("save_push_subscription", {
    p_endpoint: subscription.endpoint,
    p_p256dh: keys?.p256dh,
    p_auth: keys?.auth,
    p_user_agent: navigator.userAgent,
  });
  if (error) throw new Error(error.message);
}

export async function pushEnabled() {
  if (pushSupport() !== "supported" || Notification.permission !== "granted") return false;
  return !!(await currentSubscription()) && localStorage.getItem(ON_FLAG) === "on";
}

export async function enablePush() {
  const permission = await Notification.requestPermission();
  if (permission !== "granted") {
    throw new Error("Notifications are blocked. Allow them in your browser's site settings.");
  }
  await save(await subscribe());
  localStorage.setItem(ON_FLAG, "on");
}

export async function disablePush() {
  if (!("serviceWorker" in navigator)) return;
  localStorage.removeItem(ON_FLAG);
  const subscription = await currentSubscription();
  if (!subscription) return;
  await createClient().rpc("delete_push_subscription", { p_endpoint: subscription.endpoint });
  await subscription.unsubscribe();
}

/** On each visit: keep the server's copy current (endpoints can change). */
export async function syncPush() {
  if (pushSupport() !== "supported" || Notification.permission !== "granted") return;
  if (localStorage.getItem(ON_FLAG) !== "on") return;
  await save(await subscribe());
}
