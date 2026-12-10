"use client";

import { useEffect, useState } from "react";
import { Download, Share, SquarePlus, X } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { useInstall, type InstallState } from "@/lib/hooks/use-install";

const DISMISSED = "citypulse-install-dismissed";

function InstallSteps({ state }: { state: InstallState }) {
  if (state === "ios") {
    return (
      <ol className="list-decimal space-y-2 pl-5 text-sm">
        <li>
          Open CityPulse in <span className="font-medium">Safari</span> (or Chrome on iOS 16.4 or later).
        </li>
        <li>
          Tap <Share className="inline size-4 align-text-bottom" aria-label="Share" /> Share.
        </li>
        <li>
          Choose <SquarePlus className="inline size-4 align-text-bottom" aria-hidden="true" />{" "}
          <span className="font-medium">Add to Home Screen</span>, then Add.
        </li>
        <li>Open CityPulse from the Home Screen and sign in once. It stays signed in after that.</li>
      </ol>
    );
  }
  return (
    <ol className="list-decimal space-y-2 pl-5 text-sm">
      <li>
        Open CityPulse in <span className="font-medium">Chrome</span>.
      </li>
      <li>
        Open the ⋮ menu and choose <span className="font-medium">Install app</span> (or{" "}
        <span className="font-medium">Add to Home screen → Install</span>).
      </li>
      <li>
        If CityPulse is already on your Home Screen but opens with a browser bar, remove that icon first: it&apos;s
        an old shortcut.
      </li>
    </ol>
  );
}

/** Installs right away where the browser allows it; otherwise shows how. */
export function useInstallAction() {
  const { state, install } = useInstall();
  const [helpOpen, setHelpOpen] = useState(false);
  const run = async () => {
    if (state === "promptable") {
      if (await install()) toast.success("CityPulse is installed. Open it from your Home Screen.");
    } else {
      setHelpOpen(true);
    }
  };
  const help = (
    <Dialog open={helpOpen} onOpenChange={setHelpOpen}>
      <DialogContent className="max-w-sm">
        <DialogHeader>
          <DialogTitle>Install CityPulse</DialogTitle>
          <DialogDescription>It opens full screen like any other app, with no browser bar.</DialogDescription>
        </DialogHeader>
        <InstallSteps state={state} />
        <DialogFooter>
          <Button onClick={() => setHelpOpen(false)}>Done</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
  return { state, run, help, available: state !== "installed" && state !== "unknown" };
}

function usePhone() {
  const [phone, setPhone] = useState(false);
  useEffect(() => {
    const mq = window.matchMedia("(max-width: 767px) and (pointer: coarse)");
    const update = () => setPhone(mq.matches);
    update();
    mq.addEventListener("change", update);
    return () => mq.removeEventListener("change", update);
  }, []);
  return phone;
}

/** Whether Today should offer installing: phones using CityPulse in the browser, until dismissed. */
export function useInstallPromptVisible() {
  const { state } = useInstall();
  const phone = usePhone();
  const [dismissed, setDismissed] = useState(
    () => typeof window !== "undefined" && localStorage.getItem(DISMISSED) === "1"
  );
  const dismiss = () => {
    localStorage.setItem(DISMISSED, "1");
    setDismissed(true);
  };
  return { visible: phone && !dismissed && state !== "installed" && state !== "unknown", dismiss };
}

/** Today: offered once on phones that are using CityPulse in the browser. */
export function InstallPrompt({ onDismiss }: { onDismiss: () => void }) {
  const { state, run, help } = useInstallAction();

  return (
    <>
      <Card className="flex-row items-center gap-3 p-3" data-testid="install-prompt">
        <Download className="size-5 shrink-0 text-primary" />
        <p className="min-w-0 flex-1 text-sm">
          <span className="font-medium">Install the CityPulse app.</span>{" "}
          <span className="text-muted-foreground">
            {state === "ios" ? "Full screen, with reminders. Takes 10 seconds." : "Full screen, no browser bar."}
          </span>
        </p>
        <Button size="sm" onClick={() => void run()}>
          {state === "promptable" ? "Install" : "How"}
        </Button>
        <Button
          variant="ghost"
          size="icon"
          className="size-8"
          aria-label="Not now"
          onClick={onDismiss}
        >
          <X className="size-4" />
        </Button>
      </Card>
      {help}
    </>
  );
}
