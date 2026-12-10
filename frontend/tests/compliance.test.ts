import { describe, expect, it } from "vitest";
import { attemptsLabel, describeAudit, describeFilters, overContactCap, type AuditEntry } from "@/lib/compliance";

const entry = (action: string, details: Record<string, unknown>): AuditEntry => ({
  id: 1,
  at: "2026-12-10T10:00:00Z",
  actor: null,
  action,
  entity: null,
  entity_id: null,
  details,
});

describe("contact warning", () => {
  it("warns at the cap, not before", () => {
    expect(overContactCap(2, 3)).toBe(false);
    expect(overContactCap(3, 3)).toBe(true);
    expect(overContactCap(undefined, 3)).toBe(false);
    expect(overContactCap(99, undefined)).toBe(false);
    expect(overContactCap(99, 0)).toBe(false);
  });

  it("labels the number of tries", () => {
    expect(attemptsLabel(1, 7)).toBe("1 try this week");
    expect(attemptsLabel(3, 7)).toBe("3 tries this week");
    expect(attemptsLabel(2, 14)).toBe("2 tries in 14 days");
  });
});

describe("audit sentences", () => {
  const names = new Map([["u1", "Asha"]]);

  it("says what was exported", () => {
    expect(describeFilters({ city: "Kochi", niche: "salons", q: "spa", owner: "any" })).toBe("Kochi · salons · “spa”");
    expect(describeFilters({})).toBeNull();
    expect(describeAudit(entry("export", { rows: 1240, filters: { city: "Kochi" } }), names)).toBe("exported 1,240 leads (Kochi)");
    expect(describeAudit(entry("export", { rows: 1, filters: {} }), names)).toBe("exported 1 lead (all leads)");
  });

  it("names which part of a business was blocked", () => {
    expect(describeAudit(entry("dnc_add", { shop_name: "Cafe", phone: "9876500001", reason: "Replied STOP" }), names)).toBe(
      "added Cafe (phone 9876500001) to Do-Not-Contact — Replied STOP",
    );
    expect(describeAudit(entry("dnc_remove", { phone: "9876500001" }), names)).toBe("removed 9876500001 from Do-Not-Contact");
  });

  it("names teammates and copes with unknown actions", () => {
    expect(describeAudit(entry("bulk_assign", { count: 4, to: "u1" }), names)).toBe("gave 4 leads to Asha");
    expect(describeAudit(entry("bulk_assign", { count: 2, to: null }), names)).toBe("unassigned 2 leads");
    expect(describeAudit(entry("something_new", {}), names)).toBe("something new");
  });
});
