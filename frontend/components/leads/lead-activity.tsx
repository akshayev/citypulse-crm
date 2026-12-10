"use client";

import { Spinner } from "@/components/ui/spinner";
import { Button } from "@/components/ui/button";
import { Textarea } from "@/components/ui/textarea";
import { useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { formatDistanceToNow } from "date-fns";
import { MessageSquare, ArrowRightLeft, Sparkles, UserPlus, Phone, MessageCircle, MapPin, MapPinCheck, AlarmClock } from "lucide-react";
import { followUpLabel } from "@/lib/leads/dates";
import { formatDistance } from "@/lib/visits/geo";
import { outcomeLabel, type Channel } from "@/lib/leads/outcomes";
import { stageOf } from "@/lib/leads/stages";
import { PITCH_LANGUAGES } from "@/lib/leads/use-pitch-stream";
import { cn } from "@/lib/utils";
import { createClient } from "@/lib/supabase/client";
import { toast } from "sonner";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { useTeamOptions } from "@/lib/team/data";

interface ActivityRow {
  id: string;
  type: "note" | "status_change" | "pitch" | "assignment" | "snooze" | "checkin" | Channel;
  content: string | null;
  meta: {
    outcome?: string;
    next_follow_up_at?: string | null;
    language?: string;
    from?: string;
    to?: string;
    /** assignment: auto | admin | claim | release */
    via?: string;
    city?: string;
    /** checkin: metres from the shop's map pin, and whether that counts as at the shop */
    distance_m?: number | null;
    verified?: boolean;
  } | null;
  created_by: string | null;
  created_at: string;
}

type NameOf = (id: string | null | undefined) => string;

const ICONS = {
  note: MessageSquare,
  status_change: ArrowRightLeft,
  pitch: Sparkles,
  assignment: UserPlus,
  call: Phone,
  whatsapp: MessageCircle,
  visit: MapPin,
  snooze: AlarmClock,
  checkin: MapPinCheck,
} as const;

function assignmentTitle(a: ActivityRow, name: NameOf) {
  const m = a.meta ?? {};
  switch (m.via) {
    case "claim":
      return `Claimed by ${name(m.to)}`;
    case "release":
      return "Put back in the pool";
    case "auto":
      return `Auto-assigned to ${name(m.to)}${m.city ? ` (${m.city})` : ""}`;
    default:
      return m.from ? `Moved from ${name(m.from)} to ${name(m.to)}` : `Assigned to ${name(m.to)}`;
  }
}

/** Heading for an entry, e.g. "Call: No answer" or "New → Contacted". */
function title(a: ActivityRow, name: NameOf) {
  if (a.type === "assignment") return assignmentTitle(a, name);
  if (a.type === "checkin") {
    const away = formatDistance(a.meta?.distance_m);
    if (!away) return "Checked in";
    return a.meta?.verified ? `Checked in · ${away} from the shop ✓` : `Checked in · ${away} from the shop (not at the pin)`;
  }
  if (a.type === "snooze" && a.meta?.to) return `Snoozed to ${followUpLabel(a.meta.to)}`;
  if (a.type === "status_change" && a.meta?.from && a.meta?.to) {
    return `${stageOf(a.meta.from).label} → ${stageOf(a.meta.to).label}`;
  }
  if (a.type === "call" || a.type === "whatsapp" || a.type === "visit") {
    return outcomeLabel(`${a.type}:${a.meta?.outcome}`);
  }
  if (a.type === "pitch") {
    const lang = PITCH_LANGUAGES.find((l) => l.id === a.meta?.language)?.label;
    return `Message written${lang ? ` (${lang})` : ""}`;
  }
  return null;
}

/**
 * Lead activity timeline + note composer (D1). Status changes are auto-logged
 * by a DB trigger; notes are added here.
 */
export function LeadActivity({ leadId }: { leadId: string }) {
  const queryClient = useQueryClient();
  const [note, setNote] = useState("");
  const { user } = useCurrentUser();
  const people = useTeamOptions(user?.id, user?.role === "admin");
  const name: NameOf = (id) =>
    !id ? "someone" : id === user?.id ? "you" : (people.find((p) => p.id === id)?.label ?? "a teammate");

  const {
    data: activity = [],
    isLoading,
    isError,
  } = useQuery<ActivityRow[]>({
    queryKey: ["lead-activity", leadId],
    queryFn: async () => {
      const supabase = createClient();
      const { data, error } = await supabase
        .from("lead_activity")
        .select("id, type, content, meta, created_by, created_at")
        .eq("lead_id", leadId)
        .order("created_at", { ascending: false });
      if (error) throw error;
      return data as ActivityRow[];
    },
  });

  const addNote = useMutation({
    mutationFn: async (content: string) => {
      const supabase = createClient();
      // created_by defaults to auth.uid() server-side (RLS WITH CHECK enforces it).
      const { error } = await supabase
        .from("lead_activity")
        .insert({ lead_id: leadId, type: "note", content });
      if (error) throw error;
    },
    onSuccess: () => {
      setNote("");
      queryClient.invalidateQueries({ queryKey: ["lead-activity", leadId] });
    },
    onError: (err) =>
      toast.error(err instanceof Error ? err.message : "Failed to add note."),
  });

  function submitNote(e: React.FormEvent) {
    e.preventDefault();
    const trimmed = note.trim();
    if (!trimmed) return;
    addNote.mutate(trimmed);
  }

  return (
    <div className="flex flex-col">
      {/* Note composer */}
      <form onSubmit={submitNote} className="mb-5">
        <Textarea
          value={note}
          onChange={(e) => setNote(e.target.value)}
          rows={2}
          maxLength={2000}
          aria-label="Note"
          placeholder="Add a note about this lead…"
          className="resize-none"
        />
        <div className="flex justify-end mt-2">
          <Button type="submit" size="sm" disabled={addNote.isPending || !note.trim()}>
            {addNote.isPending && <Spinner className="text-primary-foreground" />}
            Add note
          </Button>
        </div>
      </form>

      {/* Timeline */}
      {isLoading ? (
        <div className="flex justify-center py-8">
          <Spinner className="size-6" />
        </div>
      ) : isError ? (
        <p className="text-sm text-muted-foreground text-center py-8">
          Couldn&apos;t load the activity. Close the lead and open it again.
        </p>
      ) : activity.length === 0 ? (
        <p className="text-sm text-muted-foreground text-center py-8">
          No activity yet. Status changes and notes will appear here.
        </p>
      ) : (
        <ul className="space-y-3">
          {activity.map((a) => {
            const Icon = ICONS[a.type] ?? MessageSquare;
            return (
              <li key={a.id} className="flex gap-3">
                <div className="flex size-7 shrink-0 items-center justify-center rounded-full border bg-muted">
                  <Icon className="w-3.5 h-3.5 text-primary" />
                </div>
                <div className="min-w-0 flex-1">
                  {title(a, name) && <p className="text-sm font-medium">{title(a, name)}</p>}
                  {/* The status line's text repeats its title; a draft message is long. */}
                  {a.content && a.type !== "status_change" && (
                    <p
                      className={cn(
                        "whitespace-pre-wrap break-words text-sm text-foreground",
                        a.type === "pitch" && "line-clamp-2 text-muted-foreground"
                      )}
                    >
                      {a.content}
                    </p>
                  )}
                  {a.meta?.next_follow_up_at && (
                    <p className="text-xs text-muted-foreground">Follow up: {followUpLabel(a.meta.next_follow_up_at)}</p>
                  )}
                  <p className="text-xs text-muted-foreground mt-0.5">
                    {formatDistanceToNow(new Date(a.created_at), {
                      addSuffix: true,
                    })}
                    {a.created_by ? ` · ${name(a.created_by) === "you" ? "You" : name(a.created_by)}` : ""}
                  </p>
                </div>
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}
