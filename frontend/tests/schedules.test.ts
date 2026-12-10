import { describe, expect, it } from "vitest";
import {
  budgetReserve,
  describeDays,
  describeProgress,
  formatTime,
  formatWhen,
  maxSearchesFor,
  runsPerMonth,
  scheduleError,
  searchesPerMonth,
  type ScrapeProgress,
} from "@/lib/scrapes/schedules";

describe("scheduled scrapes", () => {
  it("names the days", () => {
    expect(describeDays([5, 1, 3, 3])).toBe("Mon, Wed, Fri");
    expect(describeDays([1, 2, 3, 4, 5, 6, 7])).toBe("Every day");
    expect(describeDays([1, 2, 3, 4, 5])).toBe("Weekdays");
    expect(describeDays([7, 6])).toBe("Weekends");
  });

  it("writes India times", () => {
    expect(formatTime("09:00:00")).toBe("9:00 AM");
    expect(formatTime("00:05")).toBe("12:05 AM");
    expect(formatTime("23:30")).toBe("11:30 PM");
    const now = new Date("2026-12-10T08:00:00+05:30");
    expect(formatWhen("2026-12-10T09:00:00+05:30", now)).toBe("Today 9:00 AM");
    expect(formatWhen("2026-12-11T09:00:00+05:30", now)).toBe("Tomorrow 9:00 AM");
    expect(formatWhen("2026-12-16T09:00:00+05:30", now)).toMatch(/^Wed 16 Dec, 9:00 AM$/);
    expect(formatWhen(null, now)).toBe("—");
  });

  it("estimates search use like the backend", () => {
    expect([10, 20, 40, 60].map(maxSearchesFor)).toEqual([2, 2, 4, 6]);
    expect(runsPerMonth([1, 3, 5])).toBe(13);
    expect(searchesPerMonth([1, 3, 5], 20)).toBe(26);
    expect(budgetReserve(250)).toBe(50);
    expect(budgetReserve(5)).toBe(3);
  });

  it("describes how far a city has been searched", () => {
    const base: ScrapeProgress = {
      searched: true,
      city_exhausted: false,
      areas: 4,
      areas_done: 3,
      used_up: false,
      pages_fetched: 6,
      last_run_at: null,
    };
    expect(describeProgress({ ...base, searched: false }, "Kochi", "gyms")).toBe("Gyms in Kochi hasn't been searched yet.");
    expect(describeProgress(base, "Kochi", "gyms")).toBe("Gyms in Kochi: 1 of 4 areas left to search.");
    expect(describeProgress({ ...base, used_up: true }, "Kochi", "gyms")).toMatch(/Every area of Kochi/);
    expect(describeProgress(null, "Kochi", "gyms")).toBeNull();
  });

  it("explains database errors plainly", () => {
    expect(scheduleError({ code: "23505" })).toMatch(/already exists/);
    expect(scheduleError({ code: "42501" })).toMatch(/Only admins/);
    expect(scheduleError(null)).toBe("Something went wrong.");
  });
});
