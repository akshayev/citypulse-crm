"use client";

export const dynamic = "force-dynamic";

import { useState, useEffect, useRef, Suspense } from "react";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import { useKanbanStore } from "@/store/kanban-store";
import { AppSidebar } from "@/components/shell/app-sidebar";
import { MobileNav } from "@/components/shell/mobile-nav";
import { Topbar } from "@/components/shell/topbar";
import { CommandPalette } from "@/components/shell/command-palette";
import { ScrapeForm } from "@/components/forms/scrape-form";
import { ScrapeProgressOverlay } from "@/components/jobs/scrape-progress-overlay";
import { RunsWatcher } from "@/components/jobs/runs-watcher";
import { LeadsSync } from "@/components/leads/leads-sync";
import { Spinner } from "@/components/ui/spinner";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { useSignOut } from "@/components/shell/use-sign-out";

/**
 * Dashboard layout — sidebar (desktop) / bottom nav (phone), top bar, ⌘K palette
 * and the app-wide dialogs (scrape form, scrape progress).
 *
 * NOTE: The inner shell is wrapped in <Suspense> because it uses
 * useSearchParams(), which requires a Suspense boundary for
 * Next.js static generation (Vercel build) to succeed.
 */

function DashboardShell({ children }: { children: React.ReactNode }) {
  const router = useRouter();
  const pathname = usePathname();
  const searchParams = useSearchParams();
  const { searchQuery, setSearchQuery } = useKanbanStore();
  const [paletteOpen, setPaletteOpen] = useState(false);
  const { user } = useCurrentUser();
  const signOut = useSignOut();

  // An admin deactivated this account: the database already shows them
  // nothing; sign them out and say why.
  const signingOut = useRef(false);
  useEffect(() => {
    if (user && !user.active && !signingOut.current) {
      signingOut.current = true;
      void signOut("/login?deactivated=1");
    }
  }, [user, signOut]);

  // ?owner=me (from a "new leads for you" notification): apply once, then drop it.
  const urlOwner = searchParams.get("owner");
  useEffect(() => {
    if (urlOwner !== "me" || pathname !== "/dashboard/leads") return;
    useKanbanStore.getState().setFilters({ owner: "me" });
    const params = new URLSearchParams(window.location.search);
    params.delete("owner");
    const qs = params.toString();
    router.replace(qs ? `${pathname}?${qs}` : pathname);
  }, [urlOwner, pathname, router]);

  // URL → store: only when the URL's ?q changes from OUTSIDE (page load, back/forward).
  // Values we wrote ourselves (writtenQ) are ignored, otherwise a slow router.replace
  // would overwrite what the user has typed since (the "search undoes my typing" bug).
  const urlQ = searchParams.get("q");
  const writtenQ = useRef<string | null>(null);
  const prevUrlQ = useRef<string | null | undefined>(undefined);
  useEffect(() => {
    if (prevUrlQ.current === urlQ) return;
    prevUrlQ.current = urlQ;
    if (urlQ === writtenQ.current) return;
    if (urlQ !== null && urlQ !== useKanbanStore.getState().searchQuery) {
      setSearchQuery(urlQ);
    }
  }, [urlQ, setSearchQuery]);

  // Store → URL (debounced). Only the list and board carry ?q.
  useEffect(() => {
    if (pathname !== "/dashboard/leads" && pathname !== "/dashboard/board") return;
    const timer = setTimeout(() => {
      const currentQ = new URLSearchParams(window.location.search).get("q") || "";
      if (searchQuery !== currentQ) {
        const params = new URLSearchParams(window.location.search);
        if (searchQuery) {
          params.set("q", searchQuery);
        } else {
          params.delete("q");
        }
        writtenQ.current = searchQuery || null;
        const qs = params.toString();
        router.replace(qs ? `${pathname}?${qs}` : pathname);
      }
    }, 300);
    return () => clearTimeout(timer);
  }, [searchQuery, pathname, router]);

  return (
    <div className="flex h-dvh overflow-hidden bg-background">
      <AppSidebar />
      <div className="flex min-w-0 flex-1 flex-col">
        <Topbar onOpenPalette={() => setPaletteOpen(true)} />
        <main className="flex-1 overflow-auto p-4 pb-24 md:p-6 md:pb-6">
          <LeadsSync />
          {children}
        </main>
      </div>
      <MobileNav />
      <CommandPalette open={paletteOpen} onOpenChange={setPaletteOpen} />

      {/* App-wide dialogs */}
      <ScrapeForm />
      <ScrapeProgressOverlay />
      <RunsWatcher />
    </div>
  );
}

export default function DashboardLayout({ children }: { children: React.ReactNode }) {
  return (
    <Suspense
      fallback={
        <div className="flex h-screen items-center justify-center">
          <Spinner className="size-8" />
        </div>
      }
    >
      <DashboardShell>{children}</DashboardShell>
    </Suspense>
  );
}
