"use client";

import { useState } from "react";
import { Bell, Send } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Spinner } from "@/components/ui/spinner";
import { Switch } from "@/components/ui/switch";
import { usePush } from "@/lib/hooks/use-push";
import type { PushSupport } from "@/lib/push";

const WHY_NOT: Record<Exclude<PushSupport, "supported">, string> = {
  denied: "Notifications are blocked for this site. Allow them in your browser's site settings, then reload.",
  "needs-install":
    "On iPhone, first add CityPulse to your Home Screen: tap Share, then “Add to Home Screen”, and open it from there.",
  unsupported: "This browser can't show notifications. Try Chrome, Edge, Firefox or Safari.",
  "not-configured": "Reminders aren't set up on the server yet.",
};

export function PushSettings() {
  const { support, enabled, busy, setEnabled } = usePush();
  const [sending, setSending] = useState(false);

  async function sendTest() {
    setSending(true);
    try {
      const res = await fetch("/api/push/test", { method: "POST" });
      const body = await res.json().catch(() => null);
      if (!res.ok) throw new Error(body?.detail || body?.error || "Couldn't send the test.");
      toast.success("Test sent. It should appear in a few seconds.");
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't send the test.");
    } finally {
      setSending(false);
    }
  }

  return (
    <Card className="gap-3 p-5" data-testid="push-settings">
      <div className="flex items-center gap-2">
        <Bell className="size-4 text-primary" />
        <h2 className="text-base font-semibold">Reminders on this device</h2>
      </div>
      <p className="text-sm text-muted-foreground">
        A notification when a follow-up is due, even with CityPulse closed, and a summary each morning.
      </p>
      {support && support !== "supported" ? (
        <p className="text-sm">{WHY_NOT[support]}</p>
      ) : (
        <div className="flex flex-wrap items-center gap-3">
          <label className="flex items-center gap-2 text-sm">
            <Switch checked={enabled} disabled={busy || !support} onCheckedChange={setEnabled} aria-label="Reminders" />
            {busy ? (
              <span className="flex items-center gap-1.5">
                <Spinner /> {enabled ? "Turning off…" : "Turning on… this can take a minute"}
              </span>
            ) : enabled ? (
              "On"
            ) : (
              "Off"
            )}
          </label>
          {enabled && !busy && (
            <Button variant="outline" size="sm" onClick={sendTest} disabled={sending}>
              {sending ? <Spinner /> : <Send className="size-3.5" />}
              Send a test
            </Button>
          )}
        </div>
      )}
    </Card>
  );
}
