import { stageOf } from "@/lib/leads/stages";
import { cn } from "@/lib/utils";

export function StageBadge({ status, className }: { status: string; className?: string }) {
  const stage = stageOf(status);
  return (
    <span
      className={cn("inline-flex items-center gap-1.5 rounded-full border px-2 py-0.5 text-xs font-medium", className)}
      style={{ background: stage.tint }}
    >
      <span className={cn("size-1.5 rounded-full", stage.dot)} aria-hidden />
      {stage.label}
    </span>
  );
}
