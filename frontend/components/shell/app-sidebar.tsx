"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { PanelLeft, Zap } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";
import { useRole } from "@/lib/hooks/use-role";
import { useLocalFlag } from "@/lib/hooks/use-local-flag";
import { cn } from "@/lib/utils";
import { NAV_ITEMS, isNavActive, type NavItem } from "./nav-items";
import { ThemeToggle } from "./theme-toggle";
import { UserMenu } from "./user-menu";

function NavLink({ item, collapsed, pathname }: { item: NavItem; collapsed: boolean; pathname: string }) {
  const active = isNavActive(pathname, item.href);
  const link = (
    <Link
      href={item.href}
      aria-current={active ? "page" : undefined}
      aria-label={item.label}
      className={cn(
        "flex items-center gap-3 rounded-lg px-3 py-2 text-sm no-underline transition-colors",
        collapsed && "justify-center px-0",
        active
          ? "bg-primary/10 font-medium text-primary"
          : "text-sidebar-foreground hover:bg-accent hover:text-foreground"
      )}
    >
      <item.icon className="size-4 shrink-0" />
      {!collapsed && <span>{item.label}</span>}
    </Link>
  );
  if (!collapsed) return link;
  return (
    <Tooltip>
      <TooltipTrigger asChild>{link}</TooltipTrigger>
      <TooltipContent side="right">{item.label}</TooltipContent>
    </Tooltip>
  );
}

/** Desktop sidebar (hidden on phones, which use the bottom nav). */
export function AppSidebar() {
  const pathname = usePathname();
  const { isAdmin } = useRole();
  const [collapsed, setCollapsed] = useLocalFlag("cp-sidebar-collapsed", false);

  const work = NAV_ITEMS.filter((n) => n.group === "work");
  const admin = NAV_ITEMS.filter((n) => n.group === "admin" && isAdmin);
  const settings = NAV_ITEMS.find((n) => n.label === "Settings")!;

  return (
    <aside
      aria-label="Main navigation"
      className={cn(
        "hidden shrink-0 select-none flex-col border-r border-sidebar-border bg-sidebar transition-[width] duration-200 md:flex",
        collapsed ? "w-16" : "w-60"
      )}
    >
      <div className={cn("flex h-14 items-center gap-2.5 border-b border-sidebar-border px-4", collapsed && "justify-center px-0")}>
        <div className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-primary">
          <Zap className="size-4 text-primary-foreground" />
        </div>
        {!collapsed && (
          <div className="leading-tight">
            <p className="text-sm font-semibold text-foreground">CityPulse</p>
            <p className="text-xs text-muted-foreground">Lead CRM</p>
          </div>
        )}
      </div>

      <nav className="flex-1 space-y-5 overflow-y-auto p-3">
        <div className="space-y-1">
          {!collapsed && (
            <p className="px-3 pb-1 text-[11px] font-medium uppercase tracking-wider text-muted-foreground">Work</p>
          )}
          {work.map((i) => (
            <NavLink key={i.href} item={i} collapsed={collapsed} pathname={pathname} />
          ))}
        </div>
        {admin.length > 0 && (
          <div className="space-y-1">
            {!collapsed && (
              <p className="px-3 pb-1 text-[11px] font-medium uppercase tracking-wider text-muted-foreground">Admin</p>
            )}
            {admin.map((i) => (
              <NavLink key={i.href} item={i} collapsed={collapsed} pathname={pathname} />
            ))}
          </div>
        )}
      </nav>

      <div className="space-y-1 border-t border-sidebar-border p-3">
        <NavLink item={settings} collapsed={collapsed} pathname={pathname} />
        <div className={cn("flex items-center gap-1", collapsed && "flex-col")}>
          <ThemeToggle />
          <Button
            variant="ghost"
            size="icon"
            onClick={() => setCollapsed(!collapsed)}
            aria-label={collapsed ? "Expand sidebar" : "Collapse sidebar"}
            aria-pressed={collapsed}
          >
            <PanelLeft className="size-4" />
          </Button>
        </div>
        <UserMenu collapsed={collapsed} />
      </div>
    </aside>
  );
}
