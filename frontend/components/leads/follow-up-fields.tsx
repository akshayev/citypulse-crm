"use client";

import { useState } from "react";
import { Input } from "@/components/ui/input";
import { eveningAvailable, followUpLabel, inDays, inHours, isPast, thisEvening } from "@/lib/leads/dates";
import { Chip } from "./chip";

const DAYS = [
  { days: 1, label: "Tomorrow" },
  { days: 3, label: "3 days" },
  { days: 7, label: "1 week" },
];

const toDateInput = (d: Date) => d.toLocaleDateString("en-CA");
const toTimeInput = (d: Date) => d.toTimeString().slice(0, 5);

/** Choose when to follow up: quick picks, or any day with an optional time. */
export function FollowUpFields({ value, onChange }: { value: Date | null; onChange: (d: Date | null) => void }) {
  // "In 2 hours" moves with the clock, so remember which instant that chip chose.
  const [twoHours, setTwoHours] = useState<number | null>(null);
  const is = (d: Date) => value?.getTime() === d.getTime();

  function setDate(day: string) {
    if (!day) return onChange(null);
    onChange(new Date(`${day}T${value ? toTimeInput(value) : "10:00"}:00`));
  }

  function setTime(time: string) {
    if (!time) return;
    if (value) return onChange(new Date(`${toDateInput(value)}T${time}:00`));
    // A time on its own means the next time the clock reads it.
    const today = new Date(`${toDateInput(new Date())}T${time}:00`);
    onChange(today.getTime() > Date.now() ? today : new Date(`${toDateInput(inDays(1))}T${time}:00`));
  }

  return (
    <div className="space-y-2">
      <div className="flex flex-wrap items-center gap-1.5">
        <Chip
          active={twoHours !== null && value?.getTime() === twoHours}
          onClick={() => {
            const d = inHours(2);
            setTwoHours(d.getTime());
            onChange(d);
          }}
        >
          In 2 hours
        </Chip>
        {eveningAvailable() && (
          <Chip active={is(thisEvening())} onClick={() => onChange(thisEvening())}>
            This evening
          </Chip>
        )}
        {DAYS.map((q) => (
          <Chip key={q.days} active={is(inDays(q.days))} onClick={() => onChange(inDays(q.days))}>
            {q.label}
          </Chip>
        ))}
      </div>
      <div className="flex flex-wrap items-center gap-1.5">
        <Input
          type="date"
          aria-label="Follow-up date"
          min={toDateInput(new Date())}
          value={value ? toDateInput(value) : ""}
          onChange={(e) => setDate(e.target.value)}
          className="h-8 w-40 text-xs"
        />
        <Input
          type="time"
          aria-label="Follow-up time"
          value={value ? toTimeInput(value) : ""}
          onChange={(e) => setTime(e.target.value)}
          className="h-8 w-32 text-xs"
        />
      </div>
      {value && (
        <p className={isPast(value) ? "text-xs text-destructive" : "text-xs text-muted-foreground"}>
          {followUpLabel(value.toISOString())}
          {isPast(value) && " is in the past"}
        </p>
      )}
    </div>
  );
}
