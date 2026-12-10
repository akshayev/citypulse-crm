"use client";

import { useState } from "react";
import { Check, Copy, MessageCircle } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";

/** Show a join link with Copy and WhatsApp buttons. */
export function ShareLinkDialog({
  link,
  name,
  reason,
  onClose,
}: {
  link: string | null;
  name: string;
  /** Why we're showing a link (e.g. the email couldn't be sent). */
  reason?: string;
  onClose: () => void;
}) {
  const [copied, setCopied] = useState(false);
  const message = `Hi ${name.split(" ")[0]}, here is your link to join CityPulse: ${link}`;

  async function copy() {
    if (!link) return;
    try {
      await navigator.clipboard.writeText(link);
      setCopied(true);
      setTimeout(() => setCopied(false), 2000);
    } catch {
      (document.getElementById("share-link") as HTMLInputElement | null)?.select();
    }
  }

  return (
    <Dialog open={!!link} onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>Invite link for {name}</DialogTitle>
          <DialogDescription>
            {reason ? `${reason} ` : ""}Send this link to {name.split(" ")[0]}. It works once and expires in 24 hours.
            Making a new link stops this one working.
          </DialogDescription>
        </DialogHeader>
        <Input id="share-link" readOnly value={link ?? ""} onFocus={(e) => e.target.select()} aria-label="Invite link" />
        <div className="flex flex-wrap justify-end gap-2">
          <Button variant="outline" asChild>
            <a href={`https://wa.me/?text=${encodeURIComponent(message)}`} target="_blank" rel="noreferrer">
              <MessageCircle className="size-4" /> Send on WhatsApp
            </a>
          </Button>
          <Button onClick={copy}>
            {copied ? <Check className="size-4" /> : <Copy className="size-4" />}
            {copied ? "Copied" : "Copy link"}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
