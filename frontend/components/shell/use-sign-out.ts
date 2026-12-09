"use client";

import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";

export function useSignOut() {
  const router = useRouter();
  return async function signOut() {
    await createClient().auth.signOut();
    router.push("/login");
    router.refresh();
  };
}
