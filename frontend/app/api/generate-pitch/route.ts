import { google } from "@ai-sdk/google";
import { groq } from "@ai-sdk/groq";
import { streamText } from "ai";

export const runtime = "edge";

/**
 * AI Pitch Generation API Route
 * Source: 11-LLM-Prompt-Architecture.md
 *
 * Uses Vercel AI SDK to stream personalized cold-call scripts
 * via Server-Sent Events (SSE).
 */

import { getRouteUser, unauthorized } from "@/lib/auth/require-user";

// System prompt from 11-LLM-Prompt-Architecture.md, plus the output language.
const OUTREACH_SYSTEM_PROMPT = `You are a world-class B2B sales closer. Write a short, highly personalized WhatsApp outreach message (under 75 words) to the owner of {shop_name}.
Rules:
1. Do not use generic greetings like "Dear Sir/Madam."
2. Immediately state the specific digital problem identified in the context.
3. Propose a quick, low-friction solution.
4. End with a soft call to action.
5. Use only facts given in the context. Do not invent prices, results or claims.
6. Output plain text only. Do not use markdown formatting or emojis.
7. {language_rule}`;

const LANGUAGE_RULES: Record<string, string> = {
  en: "Write in simple, friendly English.",
  ml: "Write in natural, conversational Malayalam, using Malayalam script. Common English words such as website or Google are fine. Keep the business name as given.",
  hi: "Write in natural, conversational Hindi, using Devanagari script. Common English words such as website or Google are fine. Keep the business name as given.",
};

// Best-effort per-user burst limiter. This lives in-memory per warm isolate, so
// it is NOT a distributed guarantee — the durable, cross-instance cap is the
// per-user daily Gemini quota RPC below. Its job is to throttle rapid repeated
// clicks on "Generate pitch" from a single user within an isolate.
const PITCH_WINDOW_MS = 60_000;
const PITCH_MAX_PER_WINDOW = 10;
const pitchHits = new Map<string, number[]>();

function isRateLimited(userId: string): boolean {
  const now = Date.now();
  const recent = (pitchHits.get(userId) || []).filter(
    (t) => now - t < PITCH_WINDOW_MS
  );
  if (recent.length >= PITCH_MAX_PER_WINDOW) {
    pitchHits.set(userId, recent);
    return true;
  }
  recent.push(now);
  pitchHits.set(userId, recent);
  return false;
}

export async function POST(request: Request) {
  try {
    // Gate: only authenticated users may generate pitches (burns LLM budget).
    const { user, supabase } = await getRouteUser();
    if (!user) return unauthorized();

    if (isRateLimited(user.id)) {
      return new Response(
        JSON.stringify({ error: "Too many requests. Please slow down." }),
        { status: 429, headers: { "Content-Type": "application/json" } }
      );
    }

    // Only a lead id is accepted from the client; shop details come from the
    // database under the caller's RLS so arbitrary prompts can't be injected.
    const { leadId, language = "en" } = await request.json().catch(() => ({}));
    if (typeof leadId !== "string" || !/^[0-9a-fA-F-]{36}$/.test(leadId)) {
      return new Response(JSON.stringify({ error: "A valid leadId is required." }), {
        status: 400,
        headers: { "Content-Type": "application/json" },
      });
    }
    if (typeof language !== "string" || !Object.hasOwn(LANGUAGE_RULES, language)) {
      return new Response(JSON.stringify({ error: "Unsupported language." }), {
        status: 400,
        headers: { "Content-Type": "application/json" },
      });
    }
    const { data: lead } = await supabase
      .from("crm_leads")
      .select("heat_score, reasoning, cleaned_shops(shop_name, city, website, rating, review_count)")
      .eq("id", leadId)
      .single();
    if (!lead) {
      return new Response(JSON.stringify({ error: "Lead not found." }), {
        status: 404,
        headers: { "Content-Type": "application/json" },
      });
    }
    const shop = Array.isArray(lead.cleaned_shops) ? lead.cleaned_shops[0] : lead.cleaned_shops;
    const shopName = shop?.shop_name || "Business";
    const city = shop?.city || "";
    const reasoning = lead.reasoning || "No digital presence found.";
    const heatScore = lead.heat_score;

    // FinOps cap (spec: 03-Security). Read-only check up front; a unit is only counted
    // once Gemini actually answers, so failed calls and Groq fallbacks don't eat quota.
    const maxCalls = parseInt(
      process.env.MAX_GEMINI_CALLS_PER_DAY || process.env.NEXT_PUBLIC_GEMINI_DAILY_LIMIT || "50",
      10
    );

    const { data: hasBudget, error: rpcError } = await supabase.rpc(
      "gemini_quota_available",
      { max_calls: maxCalls }
    );

    if (rpcError || !hasBudget) {
      return new Response(
        JSON.stringify({ error: "Daily AI generation limit reached. Please try again tomorrow." }),
        { status: 429, headers: { "Content-Type": "application/json" } }
      );
    }

    // Build the personalized prompt
    const systemPrompt = OUTREACH_SYSTEM_PROMPT
      .replace("{shop_name}", () => shopName)
      .replace("{language_rule}", LANGUAGE_RULES[language]);

    const facts = [
      shop?.website ? `They have a website: ${shop.website}` : "They have no website.",
      shop?.rating ? `Google rating ${shop.rating} from ${shop.review_count ?? 0} reviews.` : "No Google rating yet.",
    ].join(" ");

    const userPrompt = `Generate a cold outreach message for ${shopName} located in ${city}.
Facts: ${facts}
Their heat score is ${heatScore}/100.
Context: ${reasoning}`;

    // Stream the response via the Vercel AI SDK, preferring Gemini and falling
    // back to the free Groq tier when Gemini errors (e.g. quota or key issues).
    const geminiModel = process.env.GEMINI_MODEL || "gemini-2.5-flash";
    const groqModel = process.env.GROQ_MODEL || "openai/gpt-oss-120b";
    const hasGroq = !!process.env.GROQ_API_KEY;

    const encoder = new TextEncoder();
    const stream = new ReadableStream<Uint8Array>({
      async start(controller) {
        let emittedAny = false;
        const run = async (
          model: Parameters<typeof streamText>[0]["model"]
        ) => {
          // streamText does not throw on provider errors: it reports them via
          // onError and the text stream simply ends empty. Capture the error so
          // an empty result triggers the Groq fallback / a visible failure.
          let streamError: unknown;
          const result = streamText({
            model,
            system: systemPrompt,
            prompt: userPrompt,
            temperature: 0.7,
            onError: ({ error }) => {
              streamError = error;
            },
          });
          for await (const chunk of result.textStream) {
            emittedAny = true;
            controller.enqueue(encoder.encode(chunk));
          }
          if (!emittedAny) {
            throw streamError ?? new Error("Model returned an empty response");
          }
        };

        try {
          await run(google(geminiModel));
          // Gemini answered: count it against the daily cap (best effort).
          const { error: countError } = await supabase.rpc("increment_gemini_calls", {
            max_calls: maxCalls,
          });
          if (countError) console.warn("Could not record Gemini usage:", countError.message);
        } catch (err) {
          console.error("Gemini pitch failed:", err);
          // Only safe to switch providers if nothing was streamed yet.
          if (hasGroq && !emittedAny) {
            try {
              await run(groq(groqModel));
            } catch (err2) {
              controller.error(err2);
              return;
            }
          } else {
            controller.error(err);
            return;
          }
        }
        controller.close();
      },
    });

    return new Response(stream, {
      headers: {
        "Content-Type": "text/plain; charset=utf-8",
        "Cache-Control": "no-cache",
      },
    });
  } catch (error) {
    console.error("Pitch generation error:", error);
    return new Response(
      JSON.stringify({ error: "Failed to generate pitch" }),
      { status: 500, headers: { "Content-Type": "application/json" } }
    );
  }
}
