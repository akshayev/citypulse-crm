import { format, isToday, isTomorrow, isYesterday } from "date-fns";

/** "Today 10:00", "Tomorrow 16:00", "12 Dec, 10:00". */
export function followUpLabel(iso: string) {
  const d = new Date(iso);
  const time = format(d, "HH:mm");
  if (isToday(d)) return `Today ${time}`;
  if (isTomorrow(d)) return `Tomorrow ${time}`;
  if (isYesterday(d)) return `Yesterday ${time}`;
  return format(d, d.getFullYear() === new Date().getFullYear() ? "d MMM, HH:mm" : "d MMM yyyy, HH:mm");
}

export function isOverdue(iso: string | null) {
  return !!iso && new Date(iso).getTime() < Date.now();
}

/** A follow-up must be later than now. */
export function isPast(d: Date) {
  return d.getTime() <= Date.now();
}

/** `days` from today at 10:00 local time. */
export function inDays(days: number) {
  const d = new Date();
  d.setDate(d.getDate() + days);
  d.setHours(10, 0, 0, 0);
  return d;
}

/** `hours` from now, rounded up to the next quarter hour. */
export function inHours(hours: number) {
  const d = new Date(Date.now() + hours * 3_600_000);
  d.setSeconds(0, 0);
  d.setMinutes(Math.ceil(d.getMinutes() / 15) * 15);
  return d;
}

/** 17:00 today; only offered before 16:00. */
export function thisEvening() {
  const d = new Date();
  d.setHours(17, 0, 0, 0);
  return d;
}

export function eveningAvailable() {
  return new Date().getHours() < 16;
}
