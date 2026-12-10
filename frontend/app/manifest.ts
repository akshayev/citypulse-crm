import type { MetadataRoute } from "next";

/** Lets phones add CityPulse to the Home Screen (required for iPhone reminders). */
export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "CityPulse CRM",
    short_name: "CityPulse",
    description: "Find, score and win local business leads.",
    start_url: "/dashboard",
    display: "standalone",
    background_color: "#f8f8f9",
    theme_color: "#0f766e",
    icons: [
      { src: "/icons/icon-192.png", sizes: "192x192", type: "image/png" },
      { src: "/icons/icon-512.png", sizes: "512x512", type: "image/png" },
      { src: "/icons/icon-512.png", sizes: "512x512", type: "image/png", purpose: "maskable" },
    ],
  };
}
