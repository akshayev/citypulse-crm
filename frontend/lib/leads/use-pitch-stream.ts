"use client";

import { useState } from "react";

export type PitchLanguage = "en" | "ml" | "hi";
export const PITCH_LANGUAGES: { id: PitchLanguage; label: string }[] = [
  { id: "en", label: "English" },
  { id: "ml", label: "Malayalam" },
  { id: "hi", label: "Hindi" },
];

/** The language of a saved message, read from its script (it isn't stored on the lead). */
export function languageOf(text: string): PitchLanguage {
  if (/[\u0D00-\u0D7F]/.test(text)) return "ml";
  if (/[\u0900-\u097F]/.test(text)) return "hi";
  return "en";
}

/** Streams a pitch from /api/generate-pitch, chunk by chunk. */
export function usePitchStream(leadId: string) {
  const [streaming, setStreaming] = useState(false);
  const [error, setError] = useState<string | null>(null);

  /** Resolves with the full message, or null if it failed. */
  async function generate(language: PitchLanguage, onText: (soFar: string) => void): Promise<string | null> {
    setStreaming(true);
    setError(null);
    try {
      const res = await fetch("/api/generate-pitch", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ leadId, language }),
      });
      if (!res.ok) {
        const body = await res.json().catch(() => null);
        throw new Error(body?.error || "Failed to generate the message.");
      }
      const reader = res.body?.getReader();
      if (!reader) throw new Error("No response body");
      const decoder = new TextDecoder();
      let text = "";
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        text += decoder.decode(value, { stream: true });
        onText(text);
      }
      if (!text.trim()) throw new Error("The AI returned an empty message. Please retry.");
      return text.trim();
    } catch (e) {
      setError(
        e instanceof Error && e.message !== "Failed to fetch"
          ? e.message
          : "The AI service failed to respond. Please retry in a moment."
      );
      return null;
    } finally {
      setStreaming(false);
    }
  }

  return { generate, streaming, error };
}
