"use client";

import { usePathname } from "next/navigation";
import { Plus, Search, Zap } from "lucide-react";
import { Button } from "@/components/ui/button";
import { useRole } from "@/lib/hooks/use-role";
import { useKanbanStore } from "@/store/kanban-store";
import { pageTitleFor } from "./nav-items";
import { RemindersBell } from "./reminders-bell";
import { ThemeToggle } from "./theme-toggle";

const SCRAPE_PAGES = ["/dashboard", "/dashboard/leads", "/dashboard/board", "/dashboard/scrapes"];

export function Topbar({ onOpenPalette }: { onOpenPalette: () => void }) {
  const pathname = usePathname();
  const { isAdmin } = useRole();
  const openScrapeModal = useKanbanStore((s) => s.openScrapeModal);

  return (
    <header className="pt-safe px-safe box-content flex h-14 shrink-0 select-none items-center gap-3 border-b border-border bg-card">
      <div className="flex size-7 items-center justify-center rounded-md bg-primary md:hidden">
        <Zap className="size-4 text-primary-foreground" />
      </div>
      <h1 className="text-sm font-semibold text-foreground md:text-base" data-testid="page-title">
        {pageTitleFor(pathname)}
      </h1>

      <div className="ml-auto flex items-center gap-2">
        <Button
          variant="outline"
          onClick={onOpenPalette}
          aria-label="Search or jump to"
          className="hidden h-9 w-64 justify-start gap-2 text-muted-foreground md:inline-flex"
        >
          <Search className="size-4" />
          <span className="flex-1 text-left text-sm font-normal">Search or jump to…</span>
          <kbd className="rounded border bg-muted px-1.5 py-0.5 font-mono text-[10px] text-muted-foreground">⌘K</kbd>
        </Button>
        <Button variant="ghost" size="icon" className="md:hidden" onClick={onOpenPalette} aria-label="Search or jump to">
          <Search className="size-4" />
        </Button>
        <RemindersBell />
        <div className="md:hidden">
          <ThemeToggle />
        </div>
        {isAdmin && SCRAPE_PAGES.includes(pathname) && (
          <Button onClick={openScrapeModal} aria-label="New scrape">
            <Plus className="size-4" />
            <span className="hidden sm:inline">New scrape</span>
          </Button>
        )}
      </div>
    </header>
  );
}
