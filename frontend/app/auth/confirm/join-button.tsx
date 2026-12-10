"use client";

import { useFormStatus } from "react-dom";
import { Button } from "@/components/ui/button";
import { Spinner } from "@/components/ui/spinner";

export function JoinButton() {
  const { pending } = useFormStatus();
  return (
    <Button type="submit" disabled={pending} className="w-full">
      {pending && <Spinner className="text-primary-foreground" />}
      {pending ? "Checking your link..." : "Join CityPulse"}
    </Button>
  );
}
