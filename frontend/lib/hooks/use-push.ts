"use client";

import { useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { disablePush, enablePush, pushEnabled, pushSupport, type PushSupport } from "@/lib/push";

/** Reminder state of this device, shared by Settings and the Today page. */
export function usePush() {
  const queryClient = useQueryClient();
  const [busy, setBusy] = useState(false);
  const { data } = useQuery<{ support: PushSupport; enabled: boolean }>({
    queryKey: ["push-status"],
    queryFn: async () => ({ support: pushSupport(), enabled: await pushEnabled() }),
    staleTime: 0,
  });

  async function setEnabled(on: boolean) {
    setBusy(true);
    try {
      if (on) await enablePush();
      else await disablePush();
      toast.success(on ? "Reminders are on for this device." : "Reminders are off for this device.");
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Couldn't change reminders.");
    } finally {
      await queryClient.invalidateQueries({ queryKey: ["push-status"] });
      setBusy(false);
    }
  }

  return { support: data?.support, enabled: data?.enabled ?? false, busy, setEnabled };
}
