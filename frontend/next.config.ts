import type { NextConfig } from "next";

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL?.replace(/\/$/, "");

const nextConfig: NextConfig = {
  // Same-origin pass-through to Supabase for networks that block *.supabase.co.
  // Only used by the browser client when NEXT_PUBLIC_SUPABASE_PROXY=true.
  async rewrites() {
    if (!supabaseUrl) return [];
    return [{ source: "/supabase/:path*", destination: `${supabaseUrl}/:path*` }];
  },
};

export default nextConfig;
