"use client";

import { Spinner } from "@/components/ui/spinner";
import { useState, useRef, useEffect } from "react";
import { Sparkles, Copy, Check } from "lucide-react";
import { useKanbanStore } from "@/store/kanban-store";
import { useQuery } from "@tanstack/react-query";
import { createClient } from "@/lib/supabase/client";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";

/**
 * AI Pitch Generator — SSE Streaming Typewriter Effect
 * Source: 06-UI-UX-Guidelines.md, 11-LLM-Prompt-Architecture.md
 *
 * Uses Server-Sent Events to stream the AI cold-calling script
 * chunk-by-chunk, replicating the ChatGPT typewriter effect.
 */
export function PitchGenerator() {
  // Remount per lead so a previous lead's pitch/error never shows on a new one.
  const pitchLeadId = useKanbanStore((st) => st.pitchLeadId);
  return <PitchGeneratorInner key={pitchLeadId ?? "none"} />;
}

function PitchGeneratorInner() {
  const { pitchModalOpen, pitchLeadId, closePitchModal } = useKanbanStore();
  const [streamedText, setStreamedText] = useState("");
  const [isStreaming, setIsStreaming] = useState(false);
  const [copied, setCopied] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const textRef = useRef<HTMLDivElement>(null);

  // Fetch lead details for the pitch
  const { data: lead } = useQuery({
    queryKey: ["lead", pitchLeadId],
    queryFn: async () => {
      if (!pitchLeadId) return null;
      const supabase = createClient();
      const { data } = await supabase
        .from("crm_leads")
        .select(`
          *,
          cleaned_shops (shop_name, phone, website, city, rating, review_count)
        `)
        .eq("id", pitchLeadId)
        .single();
      return data;
    },
    enabled: !!pitchLeadId,
  });

  // Auto-scroll to bottom during streaming
  useEffect(() => {
    if (textRef.current) {
      textRef.current.scrollTop = textRef.current.scrollHeight;
    }
  }, [streamedText]);

  async function generatePitch() {
    if (!lead) return;
    setStreamedText("");
    setIsStreaming(true);
    setError(null);

    try {
      const response = await fetch("/api/generate-pitch", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ leadId: lead.id }),
      });

      if (response.status === 429) {
        // Use the server's message (it knows the real, configurable limit)
        // rather than a hardcoded count.
        const body = await response.json().catch(() => null);
        setError(
          body?.error || "Daily AI quota reached. Try again tomorrow."
        );
        setIsStreaming(false);
        return;
      }

      if (!response.ok) {
        throw new Error("Failed to generate pitch");
      }

      // SSE streaming — read the response chunk by chunk
      const reader = response.body?.getReader();
      const decoder = new TextDecoder();

      if (!reader) throw new Error("No response body");

      let received = "";
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;

        const chunk = decoder.decode(value, { stream: true });
        received += chunk;
        setStreamedText((prev) => prev + chunk);
      }
      if (!received.trim()) throw new Error("The AI returned an empty pitch. Please retry.");

      // Keep the pitch so it isn't lost when the modal closes. Best effort: RLS only
      // lets admins / the assigned rep update a lead, and a failure here must not
      // turn a successful generation into an error.
      const { error: saveError } = await createClient()
        .from("crm_leads")
        .update({ pitch_script: received.trim() })
        .eq("id", lead.id);
      if (saveError) console.warn("Could not save pitch:", saveError.message);
    } catch (err) {
      // Drop any partial text so the error (and a clear retry) is shown
      // instead of a half-written pitch that looks complete.
      setStreamedText("");
      setError(
        err instanceof Error && err.message !== "Failed to fetch"
          ? err.message
          : "The AI service failed to respond. Please retry in a moment."
      );
      toast.error("Failed to generate pitch. Click Generate to retry.");
    } finally {
      setIsStreaming(false);
    }
  }

  function handleCopy() {
    navigator.clipboard.writeText(streamedText);
    setCopied(true);
    toast.success("Pitch copied to clipboard!");
    setTimeout(() => setCopied(false), 2000);
  }

  return (
    <Dialog open={pitchModalOpen} onOpenChange={(o) => !o && closePitchModal()}>
      <DialogContent className="max-w-lg">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2">
            <Sparkles className="size-5 text-primary" />
            AI pitch generator
          </DialogTitle>
          <DialogDescription>
            A short, personalised opening script for a call or WhatsApp message.
          </DialogDescription>
        </DialogHeader>

        {lead && (
          <div className="rounded-lg border bg-muted/50 p-3">
            <p className="text-sm font-medium text-foreground">{lead.cleaned_shops?.shop_name}</p>
            <p className="mt-0.5 text-xs text-muted-foreground">
              Heat score {lead.heat_score}
              {lead.cleaned_shops?.city ? ` • ${lead.cleaned_shops.city}` : ""}
            </p>
          </div>
        )}

        <div
          ref={textRef}
          aria-live="polite"
          className="max-h-[280px] min-h-[160px] overflow-y-auto rounded-lg border bg-background p-4 text-sm leading-relaxed text-foreground"
        >
          {streamedText ? (
            <span className="whitespace-pre-wrap">
              {streamedText}
              {isStreaming && <span className="typewriter-cursor" />}
            </span>
          ) : error ? (
            <p className="text-destructive">{error}</p>
          ) : (
            <p className="italic text-muted-foreground">Click “Generate” to create a personalised pitch script…</p>
          )}
        </div>

        <div className="flex gap-2">
          <Button onClick={generatePitch} disabled={isStreaming} className="flex-1">
            {isStreaming ? (
              <>
                <Spinner className="text-primary-foreground" />
                Generating…
              </>
            ) : (
              <>
                <Sparkles className="size-4" />
                {streamedText ? "Generate again" : "Generate pitch"}
              </>
            )}
          </Button>
          {streamedText && !isStreaming && (
            <Button variant="outline" onClick={handleCopy}>
              {copied ? <Check className="size-4 text-success" /> : <Copy className="size-4" />}
              {copied ? "Copied" : "Copy"}
            </Button>
          )}
        </div>
      </DialogContent>
    </Dialog>
  );
}
