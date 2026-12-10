import { describe, expect, it } from "vitest";
import { directionsUrl, telLink, waLink, waNumber } from "@/lib/leads/contact";
import { distanceM, formatDistance, parseLatLng } from "@/lib/visits/geo";
import { formatPhone } from "@/lib/utils";

describe("phone and map links", () => {
  it("only offers WhatsApp for Indian mobiles", () => {
    expect(waNumber("+91 98765 43210")).toBe("919876543210");
    expect(waNumber("098765 43210")).toBe("919876543210");
    expect(waNumber("0484 2345678")).toBeNull(); // landline
    expect(waNumber(null)).toBeNull();
    expect(waLink("98765 43210", "Hi & welcome")).toBe("https://wa.me/919876543210?text=Hi%20%26%20welcome");
  });

  it("keeps only digits and + in tel links", () => {
    expect(telLink("+91 (98765) 43-210")).toBe("tel:+919876543210");
    expect(formatPhone("9876543210")).toBe("98765 43210");
    expect(formatPhone("919876543210")).toBe("+91 98765 43210");
  });

  it("navigates to the stored point, else the address", () => {
    expect(directionsUrl({ lat_lng: "(9.93,76.26)" })).toContain("destination=9.93%2C76.26");
    expect(directionsUrl({ shop_name: "A", address: "B Road", city: "Kochi" })).toContain("A%2C%20B%20Road%2C%20Kochi");
  });

  it("parses points and formats distances", () => {
    expect(parseLatLng("(9.93,76.26)")).toEqual({ lat: 9.93, lng: 76.26 });
    expect(parseLatLng("nonsense")).toBeNull();
    const d = distanceM({ lat: 9.93, lng: 76.26 }, { lat: 9.94, lng: 76.26 });
    expect(d).toBeGreaterThan(1100);
    expect(d).toBeLessThan(1120);
    expect(formatDistance(42)).toBe("40 m");
    expect(formatDistance(2345)).toBe("2.3 km");
    expect(formatDistance(18400)).toBe("18 km");
    expect(formatDistance(null)).toBe("");
  });
});
