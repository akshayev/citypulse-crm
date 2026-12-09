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
import { createClient } from "@/lib/supabase/client";
import { useRole } from "@/lib/hooks/use-role";
import { cn, getHeatScoreClass } from "@/lib/utils";
import { useKanbanStore } from "@/store/kanban-store";
import { visibleNav } from "./nav-items";
import { useSignOut } from "./use-sign-out";

interface LeadHit {
  id: string;
  heat_score: number;
  status: string;
  cleaned_shops: {
    shop_name: string;
    city: string | null;
    niche: string | null;
    thumbnail_url: string | null;
    serpapi_thumbnail: string | null;
  };
}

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
  const openLeadDetail = useKanbanStore((s) => s.openLeadDetail);
  const openScrapeModal = useKanbanStore((s) => s.openScrapeModal);
  const [query, setQuery] = useState("");
  const debounced = useDebounced(query.trim(), 250);

  const { data: leads = [], isFetching } = useQuery<LeadHit[]>({
    queryKey: ["palette-leads", debounced],
    enabled: open && debounced.length >= 2,
    staleTime: 15_000,
    queryFn: async () => {
      // Escape LIKE wildcards and PostgREST separators in what the user typed.
      const term = debounced.replace(/[%_\\,()]/g, " ").trim();
      const { data, error } = await createClient()
        .from("crm_leads")
        .select(
          "id, heat_score, status, cleaned_shops!inner(shop_name, city, niche, thumbnail_url, serpapi_thumbnail)"
        )
        .ilike("cleaned_shops.shop_name", `%${term}%`)
        .order("heat_score", { ascending: false })
        .limit(8);
      if (error) throw error;
      return (data ?? []) as unknown as LeadHit[];
    },
  });

  // ⌘K / Ctrl+K toggles; "/" opens the board search on the Pipeline page.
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
                onSelect={() => run(() => openLeadDetail(l.id))}
                className="gap-3"
              >
                <ShopAvatar
                  name={l.cleaned_shops.shop_name}
                  thumbnailUrl={l.cleaned_shops.thumbnail_url}
                  serpapiThumbnail={l.cleaned_shops.serpapi_thumbnail}
                  colorKey={l.cleaned_shops.niche}
                  className="size-8 rounded-md"
                />
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-sm">{l.cleaned_shops.shop_name}</span>
                  <span className="block truncate text-xs text-muted-foreground">
                    {[l.cleaned_shops.city, l.status].filter(Boolean).join(" · ")}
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
          <p className="px-4 pb-3 pt-1 text-xs text-muted-foreground">Type 2+ letters to search leads by name.</p>
        )}
      </CommandList>
    </CommandDialog>
  );
}
