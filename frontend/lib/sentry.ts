/**
 * Frontend error reporting. It is off unless NEXT_PUBLIC_SENTRY_DSN is set, and
 * the SDK is only downloaded then.
 *
 * Search boxes and filters live in the URL and can hold business names and phone
 * numbers, so query strings are removed from everything before it is sent.
 */
export const SENTRY_DSN = process.env.NEXT_PUBLIC_SENTRY_DSN ?? "";

export function withoutQuery(url: string): string {
  const cut = url.search(/[?#]/);
  return cut === -1 ? url : url.slice(0, cut);
}

interface ScrubbableEvent {
  request?: { url?: string; query_string?: unknown; cookies?: unknown; headers?: Record<string, string>; data?: unknown };
  contexts?: object;
  breadcrumbs?: { data?: Record<string, unknown> }[];
}

export function scrubEvent<T extends ScrubbableEvent>(event: T): T {
  if (event.request) {
    if (event.request.url) event.request.url = withoutQuery(event.request.url);
    delete event.request.query_string;
    delete event.request.cookies;
    delete event.request.headers;
    delete event.request.data;
  }
  // Set by Next's server error hook, with the query string still on it.
  const nextjs = (event.contexts as { nextjs?: { request_path?: unknown } } | undefined)?.nextjs;
  if (typeof nextjs?.request_path === "string") nextjs.request_path = withoutQuery(nextjs.request_path);
  for (const crumb of event.breadcrumbs ?? []) {
    for (const [key, value] of Object.entries(crumb.data ?? {})) {
      // "url.query", "http.fragment" and the like hold the part we cut elsewhere.
      if (/(query|fragment)$/i.test(key)) delete crumb.data![key];
      else if (typeof value === "string" && /(url|^from$|^to$)/i.test(key)) crumb.data![key] = withoutQuery(value);
    }
  }
  return event;
}

export function sentryOptions() {
  return {
    dsn: SENTRY_DSN,
    environment: process.env.NEXT_PUBLIC_SENTRY_ENVIRONMENT ?? process.env.NODE_ENV,
    // Everything the SDK would collect by default is switched off.
    dataCollection: {
      userInfo: false,
      cookies: false,
      httpHeaders: false,
      httpBodies: [],
      urlQueryParams: false,
      databaseQueryData: false,
      stackFrameVariables: false,
      queues: false,
      genAI: { inputs: false, outputs: false },
      graphQL: { document: false, variables: false },
      mcp: { inputs: false, outputs: false },
    },
    tracesSampleRate: 0,
    // Console breadcrumbs can repeat anything that was logged.
    beforeBreadcrumb: <B extends { category?: string }>(crumb: B) => (crumb.category === "console" ? null : crumb),
    beforeSend: scrubEvent,
  };
}

/** For error boundaries. Always logs; also reports when Sentry is on. */
export function reportError(error: unknown) {
  console.error(error);
  if (process.env.NEXT_PUBLIC_SENTRY_DSN) {
    void import("@sentry/nextjs").then((Sentry) => Sentry.captureException(error));
  }
}
