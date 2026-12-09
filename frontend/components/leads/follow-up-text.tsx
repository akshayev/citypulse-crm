import { CalendarClock } from "lucide-react";
import { followUpLabel, isOverdue } from "@/lib/leads/dates";
import { cn } from "@/lib/utils";

export function FollowUpText({ at, className }: { at: string | null; className?: string }) {
  if (!at) return <span className={cn("text-muted-foreground", className)}>—</span>;
  const late = isOverdue(at);
  return (
    <span className={cn("inline-flex items-center gap-1 whitespace-nowrap", late && "font-medium text-destructive", className)}>
      <CalendarClock className="size-3.5" aria-hidden />
      {followUpLabel(at)}
      {late && <span className="sr-only">(overdue)</span>}
    </span>
  );
}
