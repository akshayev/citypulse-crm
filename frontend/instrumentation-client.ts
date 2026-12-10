import { sentryOptions } from "@/lib/sentry";

// Browser error reporting: only downloads the SDK when a DSN is configured.
if (process.env.NEXT_PUBLIC_SENTRY_DSN) {
  void import("@sentry/nextjs").then((Sentry) => Sentry.init(sentryOptions()));
}
