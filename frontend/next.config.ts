import type { NextConfig } from "next";
import { withSentryConfig } from "@sentry/nextjs/config";

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL?.replace(/\/$/, "");

const securityHeaders = [
  { key: "X-Frame-Options", value: "DENY" },
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  // Map and check-in need the location; nothing uses the camera or microphone.
  { key: "Permissions-Policy", value: "geolocation=(self), camera=(), microphone=()" },
];

const nextConfig: NextConfig = {
  // The Docker image runs the self-contained server; Vercel and `next start` do not use it.
  output: process.env.BUILD_STANDALONE ? "standalone" : undefined,
  poweredByHeader: false,
  async redirects() {
    // The lead list moved from /dashboard to /dashboard/leads; keep old search links working.
    return [
      { source: "/dashboard", has: [{ type: "query", key: "q" }], destination: "/dashboard/leads", permanent: false },
      // Accounts are invite-only (Phase 5).
      { source: "/signup", destination: "/login", permanent: false },
    ];
  },
  // A stale service worker would keep running old code.
  async headers() {
    return [
      { source: "/:path*", headers: securityHeaders },
      { source: "/sw.js", headers: [{ key: "Cache-Control", value: "no-cache, no-store, must-revalidate" }] },
    ];
  },
  // Same-origin pass-through to Supabase for networks that block *.supabase.co.
  // Only used by the browser client when NEXT_PUBLIC_SUPABASE_PROXY=true.
  async rewrites() {
    if (!supabaseUrl) return [];
    return [{ source: "/supabase/:path*", destination: `${supabaseUrl}/:path*` }];
  },
};

// Source maps are uploaded to Sentry only when a build has an upload token
// (SENTRY_AUTH_TOKEN, SENTRY_ORG, SENTRY_PROJECT); errors are reported either way.
export default process.env.SENTRY_AUTH_TOKEN
  ? withSentryConfig(nextConfig, {
      org: process.env.SENTRY_ORG,
      project: process.env.SENTRY_PROJECT,
      silent: true,
      sourcemaps: { deleteSourcemapsAfterUpload: true },
    })
  : nextConfig;
