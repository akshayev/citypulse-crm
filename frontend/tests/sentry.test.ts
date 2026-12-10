import { describe, expect, it } from "vitest";
import { scrubEvent, sentryOptions, withoutQuery } from "@/lib/sentry";

describe("error reports carry no search terms", () => {
  it("drops query strings and fragments", () => {
    expect(withoutQuery("https://x.test/dashboard/leads?q=9876543210#a")).toBe("https://x.test/dashboard/leads");
    expect(withoutQuery("/dashboard")).toBe("/dashboard");
  });

  it("scrubs the request and breadcrumbs", () => {
    const event = scrubEvent({
      request: { url: "https://x.test/l?q=cafe", query_string: "q=cafe", cookies: { s: "1" }, headers: { cookie: "s=1" } },
      breadcrumbs: [{ data: { url: "https://db.test/rest/v1/rpc?p_q=98765", from: "/a?q=1", to: "/b", status: 200 } }],
    });
    expect(event.request).toEqual({ url: "https://x.test/l" });
    expect(event.breadcrumbs?.[0].data).toEqual({ url: "https://db.test/rest/v1/rpc", from: "/a", to: "/b", status: 200 });
  });

  it("scrubs what the server side adds", () => {
    const event = scrubEvent({
      request: { data: { phone: "98765" } },
      contexts: { nextjs: { request_path: "/dashboard/leads?q=98765" } },
      breadcrumbs: [{ data: { "url.query": "?p=98765", "http.query": "p=98765", "url.full": "http://x.test/a?p=98765" } }],
    });
    expect(JSON.stringify(event)).not.toContain("98765");
  });

  it("never sends personal data by default or keeps console output", () => {
    const o = sentryOptions();
    expect(o.dataCollection).toMatchObject({ userInfo: false, cookies: false, httpBodies: [], urlQueryParams: false });
    expect(o.beforeBreadcrumb({ category: "console" })).toBeNull();
    expect(o.beforeBreadcrumb({ category: "fetch" })).toEqual({ category: "fetch" });
  });
});
