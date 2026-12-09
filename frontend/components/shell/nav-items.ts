import { BarChart3, LayoutGrid, Radar, Settings, User, type LucideIcon } from "lucide-react";

export interface NavItem {
  label: string;
  href: string;
  icon: LucideIcon;
  group: "work" | "admin" | "account";
  adminOnly?: boolean;
}

/** Every page in the app. Items for later phases (Today, Leads, Map) are added when their pages exist. */
export const NAV_ITEMS: NavItem[] = [
  { label: "Pipeline", href: "/dashboard", icon: LayoutGrid, group: "work" },
  { label: "Analytics", href: "/dashboard/analytics", icon: BarChart3, group: "work" },
  { label: "Scrapes", href: "/dashboard/scrapes", icon: Radar, group: "admin", adminOnly: true },
  { label: "Settings", href: "/dashboard/settings", icon: Settings, group: "account" },
  { label: "Account", href: "/dashboard/account", icon: User, group: "account" },
];

export function isNavActive(pathname: string, href: string) {
  return href === "/dashboard" ? pathname === href : pathname.startsWith(href);
}

export function pageTitleFor(pathname: string) {
  return NAV_ITEMS.find((n) => isNavActive(pathname, n.href))?.label ?? "Dashboard";
}

export function visibleNav(isAdmin: boolean) {
  return NAV_ITEMS.filter((n) => !n.adminOnly || isAdmin);
}
