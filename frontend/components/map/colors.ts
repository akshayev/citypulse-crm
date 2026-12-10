import type { LeadStatus } from "@/lib/leads/stages";

/** Pin colours. Heat follows the heat chips (hot orange, warm amber, cold slate). */
export const HEAT_COLORS = [
  { min: 70, label: "Hot (70+)", color: "#ea580c" },
  { min: 40, label: "Warm (40–69)", color: "#d97706" },
  { min: -Infinity, label: "Cold (under 40)", color: "#64748b" },
];

export const STAGE_COLORS: Record<LeadStatus, string> = {
  new: "#3b82f6",
  contacted: "#f59e0b",
  interested: "#8b5cf6",
  proposal: "#06b6d4",
  negotiating: "#6366f1",
  won: "#10b981",
  lost: "#a1a1aa",
};

export type ColorBy = "heat" | "stage";

export function pinColor(pin: { heat_score: number | null; status: LeadStatus }, by: ColorBy) {
  if (by === "stage") return STAGE_COLORS[pin.status] ?? "#64748b";
  const h = pin.heat_score ?? 0;
  return HEAT_COLORS.find((c) => h >= c.min)!.color;
}
