"use client";

import { useRouter } from "next/navigation";
import { disablePush } from "@/lib/push";
import { createClient } from "@/lib/supabase/client";

export function useSignOut() {
  const router = useRouter();
  return async function signOut(to = "/login") {
    // The next person on a shared device must not get this user's reminders.
    // Never let that hold up signing out.
    await Promise.race([disablePush().catch(() => {}), new Promise((r) => setTimeout(r, 3000))]);
    await createClient().auth.signOut();
    router.push(to);
    router.refresh();
  };
}
