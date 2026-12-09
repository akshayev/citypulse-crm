"use client";

import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { useQuery } from "@tanstack/react-query";
import { useTheme } from "next-themes";
import { Flame, LogOut, Moon, Plus, Sun } from "lucide-react";
import {
  CommandDialog,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
  CommandSeparator,
} from "@/components/ui/command";
import { ShopAvatar } from "@/components/leads/shop-avatar";
import { searchLeads } from "@/lib/leads/data";
import { stageOf } from "@/lib/leads/stages";
import type { Lead } from "@/lib/leads/types";
import { useRole } from "@/lib/hooks/use-role";
import { cn, getHeatScoreClass } from "@/lib/utils";
import { useKanbanStore } from "@/store/kanban-store";
import { visibleNav } from "./nav-items";
import { useSignOut } from "./use-sign-out";

function useDebounced<T>(value: T, ms: number) {
  const [v, setV] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setV(value), ms);
    return () => clearTimeout(t);
  }, [value, ms]);
  return v;
}

/** ⌘K / Ctrl+K: jump to a page, run an action or find a lead by name. */
export function CommandPalette({ open, onOpenChange }: { open: boolean; onOpenChange: (o: boolean) => void }) {
  const router = useRouter();
  const { isAdmin } = useRole();
  const { resolvedTheme, setTheme } = useTheme();
  const signOut = useSignOut();
  const openScrapeModal = useKanbanStore((s) => s.openScrapeModal);
  const [query, setQuery] = useState("");
  const debounced = useDebounced(query.trim(), 250);

  const { data: leads = [], isFetching } = useQuery<Lead[]>({
    queryKey: ["leads", "palette", debounced],
    enabled: open && debounced.length >= 2,
    staleTime: 15_000,
    queryFn: async () => (await searchLeads({ q: debounced, sort: "hottest", limit: 8 })).leads,
  });

  // ⌘K / Ctrl+K toggles; "/" focuses the search box on the Leads and Board views.
  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        onOpenChange(!open);
        return;
      }
      const el = e.target as HTMLElement | null;
      const typing = el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.isContentEditable);
      if (e.key === "/" && !typing && !e.metaKey && !e.ctrlKey) {
        const box = document.getElementById("board-search");
        if (box) {
          e.preventDefault();
          box.focus();
        }
      }
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [open, onOpenChange]);

  function run(fn: () => void) {
    onOpenChange(false);
    setQuery("");
    fn();
  }

  const q = query.trim().toLowerCase();
  const matches = (label: string) => !q || label.toLowerCase().includes(q);
  const pages = visibleNav(isAdmin).filter((n) => matches(n.label));
  const actions = [
    isAdmin && { label: "New scrape", icon: Plus, run: () => openScrapeModal() },
    {
      label: resolvedTheme === "dark" ? "Switch to light theme" : "Switch to dark theme",
      icon: resolvedTheme === "dark" ? Sun : Moon,
      run: () => setTheme(resolvedTheme === "dark" ? "light" : "dark"),
    },
    { label: "Sign out", icon: LogOut, run: () => void signOut() },
  ].filter((a): a is { label: string; icon: typeof Plus; run: () => void } => !!a && matches(a.label));

  return (
    <CommandDialog
      open={open}
      onOpenChange={(o) => {
        onOpenChange(o);
        if (!o) setQuery("");
      }}
      title="Search or jump to"
      description="Find a lead, go to a page or run an action"
      shouldFilter={false}
    >
      <CommandInput placeholder="Search leads, pages and actions…" value={query} onValueChange={setQuery} />
      <CommandList>
        {leads.length > 0 && (
          <CommandGroup heading="Leads">
            {leads.map((l) => (
              <CommandItem
                key={l.id}
                value={`lead-${l.id}`}
                onSelect={() => run(() => router.push(`/dashboard/leads/${l.id}`))}
                className="gap-3"
              >
                <ShopAvatar
                  name={l.cleaned_shops?.shop_name ?? "Unknown business"}
                  thumbnailUrl={l.cleaned_shops?.thumbnail_url}
                  serpapiThumbnail={l.cleaned_shops?.serpapi_thumbnail}
                  colorKey={l.cleaned_shops?.niche}
                  className="size-8 rounded-md"
                />
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-sm">{l.cleaned_shops?.shop_name ?? "Unknown business"}</span>
                  <span className="block truncate text-xs text-muted-foreground">
                    {[l.cleaned_shops?.city, stageOf(l.status).label].filter(Boolean).join(" · ")}
                  </span>
                </span>
                <span
                  className={cn(
                    "inline-flex items-center gap-1 rounded px-1.5 py-0.5 text-xs font-semibold",
                    getHeatScoreClass(l.heat_score)
                  )}
                >
                  <Flame className="size-3" />
                  {l.heat_score}
                </span>
              </CommandItem>
            ))}
          </CommandGroup>
        )}
        {debounced.length >= 2 && !isFetching && leads.length === 0 && pages.length === 0 && actions.length === 0 && (
          <CommandEmpty>No results for “{debounced}”.</CommandEmpty>
        )}
        {pages.length > 0 && (
          <>
            {leads.length > 0 && <CommandSeparator />}
            <CommandGroup heading="Go to">
              {pages.map((n) => (
                <CommandItem key={n.href} value={`page-${n.href}`} onSelect={() => run(() => router.push(n.href))}>
                  <n.icon className="size-4" /> {n.label}
                </CommandItem>
              ))}
            </CommandGroup>
          </>
        )}
        {actions.length > 0 && (
          <>
            <CommandSeparator />
            <CommandGroup heading="Actions">
              {actions.map((a) => (
                <CommandItem key={a.label} value={`action-${a.label}`} onSelect={() => run(a.run)}>
                  <a.icon className="size-4" /> {a.label}
                </CommandItem>
              ))}
            </CommandGroup>
          </>
        )}
        {q.length < 2 && leads.length === 0 && (
          <p className="px-4 pb-3 pt-1 text-xs text-muted-foreground">Type 2+ letters to search leads by name, city or phone.</p>
        )}
      </CommandList>
    </CommandDialog>
  );
}
