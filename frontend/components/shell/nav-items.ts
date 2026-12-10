import { BarChart3, CalendarCheck, MapPinned, Radar, ScrollText, Settings, User, Users, UsersRound, type LucideIcon } from "lucide-react";

export interface NavItem {
  label: string;
  href: string;
  icon: LucideIcon;
  group: "work" | "admin" | "account";
  adminOnly?: boolean;
}

/** Every page in the app. */
export const NAV_ITEMS: NavItem[] = [
  { label: "Today", href: "/dashboard", icon: CalendarCheck, group: "work" },
  { label: "Leads", href: "/dashboard/leads", icon: Users, group: "work" },
  { label: "Map", href: "/dashboard/map", icon: MapPinned, group: "work" },
  { label: "Analytics", href: "/dashboard/analytics", icon: BarChart3, group: "work" },
  { label: "Scrapes", href: "/dashboard/scrapes", icon: Radar, group: "admin", adminOnly: true },
  { label: "Team", href: "/dashboard/users", icon: UsersRound, group: "admin", adminOnly: true },
  { label: "Audit log", href: "/dashboard/audit", icon: ScrollText, group: "admin", adminOnly: true },
  { label: "Settings", href: "/dashboard/settings", icon: Settings, group: "account" },
  { label: "Account", href: "/dashboard/account", icon: User, group: "account" },
];

/** The Leads item covers the list, the board and every lead page. */
export function isNavActive(pathname: string, href: string) {
  if (href === "/dashboard") return pathname === href;
  if (href === "/dashboard/leads") return pathname.startsWith(href) || pathname.startsWith("/dashboard/board");
  return pathname.startsWith(href);
}

export function pageTitleFor(pathname: string) {
  if (pathname.startsWith("/dashboard/leads/")) return "Lead";
  return NAV_ITEMS.find((n) => isNavActive(pathname, n.href))?.label ?? "Dashboard";
}

/** Phone bottom bar: four pages plus More. Admins get Team instead of Analytics. */
export function phonePrimary(isAdmin: boolean) {
  const hrefs = isAdmin
    ? ["/dashboard", "/dashboard/leads", "/dashboard/map", "/dashboard/users"]
    : ["/dashboard", "/dashboard/leads", "/dashboard/map", "/dashboard/analytics"];
  return hrefs.map((h) => NAV_ITEMS.find((n) => n.href === h)!);
}

export function visibleNav(isAdmin: boolean) {
  return NAV_ITEMS.filter((n) => !n.adminOnly || isAdmin);
}
