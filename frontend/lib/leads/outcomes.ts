/** Contact outcomes and lost reasons (mirrors log_lead_outcome in the database). */
import { type LeadStatus, stageRank } from "./stages";

export type Channel = "call" | "whatsapp" | "visit";
export type LostReason =
  | "not_interested"
  | "too_expensive"
  | "has_provider"
  | "wrong_contact"
  | "business_closed"
  | "do_not_contact"
  | "other";

export interface Outcome {
  id: string;
  label: string;
  /** Stage this result suggests. */
  stage?: LeadStatus;
  lostReason?: LostReason;
  /** Default next follow-up, in days. */
  followUpDays?: number;
}

export const CHANNELS: { id: Channel; label: string }[] = [
  { id: "call", label: "Call" },
  { id: "whatsapp", label: "WhatsApp" },
  { id: "visit", label: "Visit" },
];

export const OUTCOMES: Record<Channel, Outcome[]> = {
  call: [
    { id: "no_answer", label: "No answer", followUpDays: 1 },
    { id: "busy", label: "Busy, call back", followUpDays: 1 },
    { id: "interested", label: "Interested", stage: "interested", followUpDays: 3 },
    { id: "meeting_booked", label: "Meeting booked", stage: "negotiating", followUpDays: 2 },
    { id: "not_interested", label: "Not interested", stage: "lost", lostReason: "not_interested" },
    { id: "wrong_number", label: "Wrong number", stage: "lost", lostReason: "wrong_contact" },
  ],
  whatsapp: [
    { id: "sent", label: "Message sent", stage: "contacted", followUpDays: 2 },
    { id: "replied_interested", label: "Replied, interested", stage: "interested", followUpDays: 2 },
    { id: "no_reply", label: "No reply", followUpDays: 3 },
    { id: "replied_not_interested", label: "Replied, not interested", stage: "lost", lostReason: "not_interested" },
  ],
  visit: [
    { id: "met_interested", label: "Met owner, interested", stage: "interested", followUpDays: 3 },
    { id: "owner_unavailable", label: "Owner not there", followUpDays: 2 },
    { id: "met_not_interested", label: "Met, not interested", stage: "lost", lostReason: "not_interested" },
    { id: "shop_closed", label: "Shop has closed", stage: "lost", lostReason: "business_closed" },
  ],
};

export const LOST_REASONS: { id: LostReason; label: string }[] = [
  { id: "not_interested", label: "Not interested" },
  { id: "too_expensive", label: "Too expensive" },
  { id: "has_provider", label: "Already has a provider" },
  { id: "wrong_contact", label: "Wrong contact details" },
  { id: "business_closed", label: "Business closed" },
  { id: "do_not_contact", label: "Asked not to be contacted" },
  { id: "other", label: "Other" },
];

export function lostReasonLabel(id: string | null | undefined) {
  return LOST_REASONS.find((r) => r.id === id)?.label ?? "—";
}

/** "call:no_answer" -> "Call: No answer". */
export function outcomeLabel(value: string | null | undefined) {
  if (!value) return null;
  const [channel, outcome] = value.split(":") as [Channel, string];
  const c = CHANNELS.find((x) => x.id === channel)?.label;
  const o = OUTCOMES[channel]?.find((x) => x.id === outcome)?.label;
  return c && o ? `${c}: ${o}` : value;
}

/** The stage to pre-select: outcomes move a lead forward or to Lost, never backwards. */
export function suggestedStage(current: LeadStatus, outcome: Outcome | undefined): LeadStatus {
  if (outcome?.stage === "lost") return "lost";
  const base: LeadStatus = current === "new" || current === "lost" ? "contacted" : current;
  if (!outcome?.stage || current === "won") return base;
  return stageRank(outcome.stage) > stageRank(base) ? outcome.stage : base;
}
