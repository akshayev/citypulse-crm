"use client";

import { useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Check, Copy, MessageCircle, Save, Sparkles } from "lucide-react";
import { announceClaim } from "@/lib/leads/mutations";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Spinner } from "@/components/ui/spinner";
import { Textarea } from "@/components/ui/textarea";
import { createClient } from "@/lib/supabase/client";
import { waLink } from "@/lib/leads/contact";
import { useContactGuard } from "./contact-guard";
import type { Lead } from "@/lib/leads/types";
import { PITCH_LANGUAGES, languageOf, usePitchStream, type PitchLanguage } from "@/lib/leads/use-pitch-stream";

/**
 * The outreach message: generate it in a language, edit it, then send it
 * yourself from WhatsApp (one lead at a time, never automated).
 */
export function PitchPanel({
  lead,
  onSent,
  attempts,
  dnc,
}: {
  lead: Lead;
  onSent: () => void;
  /** Calls + WhatsApp in the team's window (Phase 9 contact cap). */
  attempts?: number;
  /** Undefined while the Do-Not-Contact check is still running. */
  dnc: boolean | undefined;
}) {
  const { guard, dialog: contactDialog } = useContactGuard();
  const queryClient = useQueryClient();
  const [language, setLanguage] = useState<PitchLanguage>(() => languageOf(lead.pitch_script ?? ""));
  const [text, setText] = useState(lead.pitch_script ?? "");
  const [saved, setSaved] = useState(lead.pitch_script ?? "");
  const [copied, setCopied] = useState(false);
  const { generate, streaming, error } = usePitchStream(lead.id);
  const wa = waLink(lead.cleaned_shops?.phone, text.trim());
  const dirty = !streaming && text.trim() !== "" && text.trim() !== saved.trim();

  async function save(value: string) {
    const { error: saveError } = await createClient().rpc("save_lead_pitch", {
      p_lead: lead.id,
      p_text: value.trim(),
      p_language: language,
    });
    if (saveError) {
      toast.error(`Couldn't save the message: ${saveError.message}`);
      return;
    }
    setSaved(value);
    if (!lead.assigned_to) announceClaim();
    queryClient.invalidateQueries({ queryKey: ["leads"] });
    queryClient.invalidateQueries({ queryKey: ["lead-activity", lead.id] });
  }

  async function onGenerate() {
    const previous = text;
    setText("");
    const result = await generate(language, setText);
    if (result === null) {
      setText(previous);
      return;
    }
    setText(result);
    await save(result);
  }

  async function copy() {
    await navigator.clipboard.writeText(text.trim());
    setCopied(true);
    toast.success("Message copied.");
    setTimeout(() => setCopied(false), 2000);
  }

  return (
    <Card id="pitch" className="scroll-mt-4 gap-3 p-4" data-testid="pitch-panel">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="flex items-center gap-2 text-base font-semibold">
          <Sparkles className="size-4 text-primary" /> WhatsApp message
        </h2>
        <div className="flex items-center gap-2">
          <select
            aria-label="Message language"
            value={language}
            onChange={(e) => setLanguage(e.target.value as PitchLanguage)}
            className="h-8 rounded-md border border-input bg-background px-2 text-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/40"
          >
            {PITCH_LANGUAGES.map((l) => (
              <option key={l.id} value={l.id}>
                {l.label}
              </option>
            ))}
          </select>
          <Button size="sm" variant="secondary" onClick={onGenerate} disabled={streaming}>
            {streaming ? <Spinner /> : <Sparkles className="size-3.5" />}
            {streaming ? "Writing…" : text ? "Write again" : "Write with AI"}
          </Button>
        </div>
      </div>

      <Textarea
        aria-label="WhatsApp message"
        value={text}
        readOnly={streaming}
        onChange={(e) => setText(e.target.value)}
        rows={6}
        maxLength={2000}
        placeholder="Write a message yourself, or let AI draft one from this business's details."
      />
      {error && (
        <p className="text-xs text-destructive" role="alert">
          {error}
        </p>
      )}

      <div className="flex flex-wrap gap-2">
        {dnc !== false ? (
          <Button size="sm" disabled title={dnc ? "On the Do-Not-Contact list" : "Checking the Do-Not-Contact list"}>
            <MessageCircle className="size-3.5" /> Send on WhatsApp
          </Button>
        ) : wa && text.trim() ? (
          <Button asChild size="sm">
            <a
              href={wa}
              target="_blank"
              rel="noopener noreferrer"
              onClick={(e) =>
                guard({
                  event: e,
                  name: lead.cleaned_shops?.shop_name || "this business",
                  attempts,
                  dnc,
                  href: wa,
                  external: true,
                  onProceed: () => {
                    if (dirty) void save(text);
                    onSent();
                  },
                })
              }
            >
              <MessageCircle className="size-3.5" /> Send on WhatsApp
            </a>
          </Button>
        ) : (
          <Button size="sm" disabled title={waLink(lead.cleaned_shops?.phone) ? "Write a message first" : "Not a mobile number"}>
            <MessageCircle className="size-3.5" /> Send on WhatsApp
          </Button>
        )}
        <Button size="sm" variant="outline" onClick={copy} disabled={!text.trim() || streaming}>
          {copied ? <Check className="size-3.5 text-success" /> : <Copy className="size-3.5" />}
          {copied ? "Copied" : "Copy"}
        </Button>
        {dirty && (
          <Button size="sm" variant="ghost" onClick={() => void save(text)}>
            <Save className="size-3.5" /> Save edit
          </Button>
        )}
      </div>
      {contactDialog}
    </Card>
  );
}
