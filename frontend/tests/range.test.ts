import { describe, expect, it } from "vitest";
import {
  formatDay,
  formatRange,
  istToday,
  presetOf,
  presetRange,
  previousRange,
  rangeDays,
  rangeFromParams,
  rangeProblem,
} from "@/lib/analytics/range";

const T = "2026-12-10"; // a Thursday

describe("analytics date ranges", () => {
  it("takes today from India time (midnight is 18:30 UTC)", () => {
    expect(istToday(new Date("2026-12-09T18:29:00Z"))).toBe("2026-12-09");
    expect(istToday(new Date("2026-12-09T18:31:00Z"))).toBe("2026-12-10");
  });

  it("builds presets", () => {
    expect(presetRange("week", T)).toEqual({ from: "2026-12-07", to: T });
    expect(presetRange("week", "2026-12-07")).toEqual({ from: "2026-12-07", to: "2026-12-07" });
    expect(presetRange("week", "2026-12-13")).toEqual({ from: "2026-12-07", to: "2026-12-13" });
    expect(presetRange("month", T)).toEqual({ from: "2026-12-01", to: T });
    expect(presetRange("last_month", T)).toEqual({ from: "2026-11-01", to: "2026-11-30" });
    expect(presetRange("last_month", "2026-01-15")).toEqual({ from: "2025-12-01", to: "2025-12-31" });
    expect(presetRange("last_month", "2024-03-31")).toEqual({ from: "2024-02-01", to: "2024-02-29" });
    expect(presetRange("90d", T)).toEqual({ from: "2026-09-12", to: T });
    expect(rangeDays(presetRange("90d", T))).toBe(90);
    expect(presetRange("year", T)).toEqual({ from: "2026-01-01", to: T });
  });

  it("compares with the period just before", () => {
    expect(previousRange({ from: "2020-03-01", to: "2020-03-31" })).toEqual({ from: "2020-01-30", to: "2020-02-29" });
  });

  it("recognises presets and rejects bad ranges", () => {
    expect(presetOf({ from: "2026-12-01", to: T }, T)).toBe("month");
    expect(presetOf({ from: "2026-12-02", to: T }, T)).toBe("custom");
    expect(rangeProblem({ from: "2026-12-05", to: "2026-12-01" })).toBe("The start date is after the end date.");
    expect(rangeProblem({ from: "2025-01-01", to: "2026-12-01" })).toMatch(/400/);
    expect(rangeProblem({ from: "2026-02-30", to: "2026-03-01" })).toBe("Pick both dates.");
  });

  it("reads the URL, falling back to this month", () => {
    expect(rangeFromParams("junk", null, T)).toEqual(presetRange("month", T));
    expect(rangeFromParams("2026-11-01", "2026-11-05", T)).toEqual({ from: "2026-11-01", to: "2026-11-05" });
  });

  it("formats days and ranges", () => {
    expect(formatRange({ from: "2026-12-01", to: T }, T)).toBe("1 Dec – 10 Dec");
    expect(formatDay("2025-12-01", T)).toBe("1 Dec 2025");
  });
});
