import type { NextConfig } from "next";
import { withSentryConfig } from "@sentry/nextjs/config";

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL?.replace(/\/$/, "");

const nextConfig: NextConfig = {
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
    return [{ source: "/sw.js", headers: [{ key: "Cache-Control", value: "no-cache, no-store, must-revalidate" }] }];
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
