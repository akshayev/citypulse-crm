import { format, isToday, isTomorrow, isYesterday } from "date-fns";

/** "Today 10:00", "Tomorrow 10:00", "12 Dec". */
export function followUpLabel(iso: string) {
  const d = new Date(iso);
  const time = format(d, "HH:mm");
  if (isToday(d)) return `Today ${time}`;
  if (isTomorrow(d)) return `Tomorrow ${time}`;
  if (isYesterday(d)) return `Yesterday ${time}`;
  return format(d, d.getFullYear() === new Date().getFullYear() ? "d MMM" : "d MMM yyyy");
}

export function isOverdue(iso: string | null) {
  return !!iso && new Date(iso).getTime() < Date.now();
}

/** `days` from today at 10:00 local time. */
export function inDays(days: number) {
  const d = new Date();
  d.setDate(d.getDate() + days);
  d.setHours(10, 0, 0, 0);
  return d;
}
