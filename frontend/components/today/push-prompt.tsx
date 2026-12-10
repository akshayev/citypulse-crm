"use client";

import { useState } from "react";
import { BellRing, X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { usePush } from "@/lib/hooks/use-push";

const DISMISSED = "citypulse-push-prompt-dismissed";

/** Offered once: turn on reminders for this device. */
export function PushPrompt() {
  const { support, enabled, busy, setEnabled } = usePush();
  const [dismissed, setDismissed] = useState(
    () => typeof window !== "undefined" && localStorage.getItem(DISMISSED) === "1"
  );

  // `support` is only known in the browser, so nothing renders on the server.
  if (dismissed || enabled || support !== "supported") return null;

  return (
    <Card className="flex-row items-center gap-3 p-3" data-testid="push-prompt">
      <BellRing className="size-5 shrink-0 text-primary" />
      <p className="min-w-0 flex-1 text-sm">
        <span className="font-medium">Get reminders on this device.</span>{" "}
        <span className="text-muted-foreground">A notification when a follow-up is due.</span>
      </p>
      <Button size="sm" onClick={() => setEnabled(true)} disabled={busy}>
        {busy ? "Turning on…" : "Turn on"}
      </Button>
      <Button
        variant="ghost"
        size="icon"
        className="size-8"
        aria-label="Not now"
        onClick={() => {
          localStorage.setItem(DISMISSED, "1");
          setDismissed(true);
        }}
      >
        <X className="size-4" />
      </Button>
    </Card>
  );
}
