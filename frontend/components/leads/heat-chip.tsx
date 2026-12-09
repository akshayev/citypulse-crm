import { Flame } from "lucide-react";
import { cn, getHeatScoreClass } from "@/lib/utils";

export function HeatChip({ score, label, className }: { score: number; label?: string; className?: string }) {
  return (
    <span
      className={cn(
        "inline-flex items-center gap-1 rounded-md px-1.5 py-0.5 text-xs font-semibold tabular-nums",
        getHeatScoreClass(score),
        className
      )}
      title="Heat score"
    >
      <Flame className="size-3" />
      {label}
      {score}
    </span>
  );
}
