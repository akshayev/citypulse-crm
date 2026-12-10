"use client";

import { useState } from "react";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { Download, Ellipsis, LogOut } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { useRole } from "@/lib/hooks/use-role";
import { cn } from "@/lib/utils";
import { isNavActive } from "./nav-items";
import { NAV_ITEMS } from "./nav-items";
import { ThemeSegmented } from "./theme-toggle";
import { useInstallAction } from "./install-app";
import { useSignOut } from "./use-sign-out";

/** Phone bottom navigation: three primary pages + a "More" sheet. */
export function MobileNav() {
  const pathname = usePathname();
  const { isAdmin } = useRole();
  const signOut = useSignOut();
  const [moreOpen, setMoreOpen] = useState(false);
  const installAction = useInstallAction();

  const primary = NAV_ITEMS.filter((n) => n.group === "work" || (n.adminOnly && isAdmin));
  const more = NAV_ITEMS.filter((n) => !primary.includes(n));
  const moreActive = more.some((n) => isNavActive(pathname, n.href));

  const tab =
    "flex flex-1 flex-col items-center justify-center gap-0.5 py-2 text-[11px] no-underline transition-colors";

  return (
    <>
      <nav
        aria-label="Main navigation"
        className="pb-safe fixed inset-x-0 bottom-0 z-30 flex select-none border-t border-border bg-card md:hidden"
      >
        {primary.map((n) => {
          const active = isNavActive(pathname, n.href);
          return (
            <Link
              key={n.href}
              href={n.href}
              aria-current={active ? "page" : undefined}
              className={cn(tab, active ? "font-medium text-primary" : "text-muted-foreground")}
            >
              <n.icon className="size-5" />
              {n.label}
            </Link>
          );
        })}
        <button
          onClick={() => setMoreOpen(true)}
          aria-label="More"
          className={cn(tab, moreActive ? "font-medium text-primary" : "text-muted-foreground")}
        >
          <Ellipsis className="size-5" />
          More
        </button>
      </nav>

      <Sheet open={moreOpen} onOpenChange={setMoreOpen}>
        <SheetContent side="bottom" className="rounded-t-2xl pb-[calc(2rem+env(safe-area-inset-bottom))]">
          <SheetHeader>
            <SheetTitle>More</SheetTitle>
            <SheetDescription className="sr-only">Other pages, theme and sign out</SheetDescription>
          </SheetHeader>
          <div className="space-y-4 px-4">
            <div className="space-y-1">
              {more.map((n) => (
                <Link
                  key={n.href}
                  href={n.href}
                  onClick={() => setMoreOpen(false)}
                  aria-current={isNavActive(pathname, n.href) ? "page" : undefined}
                  className="flex items-center gap-3 rounded-lg px-3 py-3 text-sm text-foreground no-underline hover:bg-accent"
                >
                  <n.icon className="size-4 text-muted-foreground" /> {n.label}
                </Link>
              ))}
            </div>
            {installAction.available && (
              <Button
                variant="outline"
                className="w-full justify-start"
                onClick={() => {
                  setMoreOpen(false);
                  void installAction.run();
                }}
              >
                <Download className="size-4" /> Install app
              </Button>
            )}
            <ThemeSegmented />
            <Button variant="outline" className="w-full justify-start text-destructive" onClick={() => void signOut()}>
              <LogOut className="size-4" /> Sign out
            </Button>
          </div>
        </SheetContent>
      </Sheet>
      {installAction.help}
    </>
  );
}
