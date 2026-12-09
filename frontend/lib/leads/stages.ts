/** The single source for pipeline stages (mirrors the `lead_status` enum). */
export const STAGES = [
  { id: "new", label: "New", dot: "bg-blue-500", tint: "var(--stage-new)" },
  { id: "contacted", label: "Contacted", dot: "bg-amber-500", tint: "var(--stage-contacted)" },
  { id: "interested", label: "Interested", dot: "bg-violet-500", tint: "var(--stage-interested)" },
  { id: "proposal", label: "Proposal sent", dot: "bg-cyan-500", tint: "var(--stage-proposal)" },
  { id: "negotiating", label: "Negotiating", dot: "bg-indigo-500", tint: "var(--stage-negotiating)" },
  { id: "won", label: "Won", dot: "bg-emerald-500", tint: "var(--stage-won)" },
  { id: "lost", label: "Lost", dot: "bg-zinc-400", tint: "var(--stage-lost)" },
] as const;

export type LeadStatus = (typeof STAGES)[number]["id"];

export function stageOf(id: string) {
  return STAGES.find((s) => s.id === id) ?? STAGES[0];
}

export function stageRank(id: LeadStatus) {
  return STAGES.findIndex((s) => s.id === id);
}

export function isClosed(status: string) {
  return status === "won" || status === "lost";
}
