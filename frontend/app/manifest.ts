import type { MetadataRoute } from "next";

/**
 * Makes CityPulse installable as an app (no browser bar) on Android, iPhone and
 * desktop. Installing also lets iPhones show reminders.
 */
export default function manifest(): MetadataRoute.Manifest {
  return {
    id: "/",
    name: "CityPulse CRM",
    short_name: "CityPulse",
    description: "Find, score and win local business leads.",
    start_url: "/dashboard",
    scope: "/",
    display: "standalone",
    display_override: ["standalone"],
    background_color: "#f8f8f9",
    theme_color: "#ffffff",
    categories: ["business", "productivity"],
    icons: [
      { src: "/icons/icon-192.png", sizes: "192x192", type: "image/png", purpose: "any" },
      { src: "/icons/icon-512.png", sizes: "512x512", type: "image/png", purpose: "any" },
      // The glyph sits well inside the safe zone, so the same artwork works as maskable.
      { src: "/icons/icon-512.png", sizes: "512x512", type: "image/png", purpose: "maskable" },
    ],
    shortcuts: [
      { name: "Today", url: "/dashboard", icons: [{ src: "/icons/icon-192.png", sizes: "192x192" }] },
      { name: "Leads", url: "/dashboard/leads", icons: [{ src: "/icons/icon-192.png", sizes: "192x192" }] },
      { name: "Today's visits", url: "/dashboard/map?plan=1", icons: [{ src: "/icons/icon-192.png", sizes: "192x192" }] },
    ],
    screenshots: [
      { src: "/screenshots/today-phone.png", sizes: "780x1688", type: "image/png", form_factor: "narrow", label: "Today's follow-ups" },
      { src: "/screenshots/leads-wide.png", sizes: "1440x900", type: "image/png", form_factor: "wide", label: "Leads" },
    ],
  };
}
