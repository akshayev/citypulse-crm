"use client";

export const dynamic = "force-dynamic";

import { useState, useEffect, useRef, Suspense } from "react";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import Link from "next/link";
import { createClient } from "@/lib/supabase/client";
import { useKanbanStore } from "@/store/kanban-store";
import {
  LayoutDashboard,
  Flame,
  Settings,
  LogOut,
  Menu,
  X,
  Search,
  Zap,
  BarChart3,
  User,
} from "lucide-react";

import { cn } from "@/lib/utils";

/**
 * Dashboard Layout — Sidebar + Topbar + Content Area
 * Source: 06-UI-UX-Guidelines.md (glassmorphic sidebar)
 *
 * NOTE: The inner shell is wrapped in <Suspense> because it uses
 * useSearchParams(), which requires a Suspense boundary for
 * Next.js static generation (Vercel build) to succeed.
 */

// ─── Inner shell (uses useSearchParams — must be inside Suspense) ─────────────
function DashboardShell({ children }: { children: React.ReactNode }) {
  const router = useRouter();
  const pathname = usePathname();
  const searchParams = useSearchParams();
  const { sidebarOpen, toggleSidebar, searchQuery, setSearchQuery } =
    useKanbanStore();
  const [user, setUser] = useState<{ email?: string; full_name?: string } | null>(null);

  useEffect(() => {
    const supabase = createClient();
    supabase.auth.getUser().then(({ data }) => {
      if (data?.user) {
        setUser({
          email: data.user.email,
          full_name: data.user.user_metadata?.full_name,
        });
      }
    });
  }, []);

  // On phones the sidebar overlays the content: start closed.
  useEffect(() => {
    if (window.innerWidth < 768 && useKanbanStore.getState().sidebarOpen) {
      useKanbanStore.getState().toggleSidebar();
    }
  }, []);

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

  // Store → URL (debounced).
  useEffect(() => {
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

  async function handleLogout() {
    const supabase = createClient();
    await supabase.auth.signOut();
    router.push("/login");
    router.refresh();
  }

  const navItems = [
    { label: "Pipeline", icon: LayoutDashboard, href: "/dashboard" },
    { label: "Analytics", icon: BarChart3, href: "/dashboard/analytics" },
    { label: "Account", icon: User, href: "/dashboard/account" },
    { label: "Settings", icon: Settings, href: "/dashboard/settings" },
  ];

  const isActive = (href: string) =>
    href === "/dashboard" ? pathname === href : pathname.startsWith(href);
  const pageTitle =
    navItems.find((n) => isActive(n.href))?.label ?? "Dashboard";

  return (
    <div className="flex h-screen overflow-hidden">
      {/* Mobile Overlay */}
      {sidebarOpen && (
        <div
          className="fixed inset-0 bg-background/80 backdrop-blur-sm z-20 md:hidden"
          onClick={toggleSidebar}
        />
      )}

      {/* ====== SIDEBAR ====== */}
      <aside
        className={cn(
          "fixed md:static inset-y-0 left-0 glass-card rounded-none border-0 border-r border-glass-border flex flex-col transition-all duration-300 shrink-0 z-30",
          sidebarOpen ? "translate-x-0 w-64" : "-translate-x-full md:translate-x-0 w-64 md:w-16"
        )}
      >
        {/* Logo */}
        <div className="p-4 flex items-center gap-3 border-b border-glass-border">
          <div className="w-9 h-9 rounded-lg bg-gradient-to-br from-accent to-accent-light flex items-center justify-center shrink-0">
            <Zap className="w-5 h-5 text-white" />
          </div>
          {sidebarOpen && (
            <div className="animate-fade-in">
              <h2 className="text-sm font-bold text-text-primary">CityPulse</h2>
              <p className="text-xs text-text-muted">AI CRM</p>
            </div>
          )}
        </div>

        {/* Navigation */}
        <nav className="flex-1 p-3 space-y-1">
          {navItems.map((item) => (
            <Link
              key={item.href}
              href={item.href}
              onClick={() => {
                if (window.innerWidth < 768 && sidebarOpen) toggleSidebar();
              }}
              aria-current={isActive(item.href) ? "page" : undefined}
              aria-label={item.label}
              className={cn(
                "flex items-center gap-3 px-3 py-2.5 rounded-lg text-sm hover:bg-glass-hover hover:text-text-primary transition-all no-underline",
                isActive(item.href)
                  ? "bg-accent/10 text-accent font-medium"
                  : "text-text-secondary"
              )}
            >
              <item.icon className="w-4 h-4 shrink-0" />
              {sidebarOpen && (
                <span className="animate-fade-in">{item.label}</span>
              )}
            </Link>
          ))}
        </nav>

        {/* User Info */}
        <div className="p-3 border-t border-glass-border">
          <div className="flex items-center gap-3 px-3 py-2">
            <div className="w-8 h-8 rounded-full bg-accent/20 flex items-center justify-center shrink-0">
              <span className="text-xs font-bold text-accent">
                {user?.full_name?.[0] || user?.email?.[0]?.toUpperCase() || "?"}
              </span>
            </div>
            {sidebarOpen && (
              <div className="flex-1 min-w-0 animate-fade-in">
                <p className="text-xs font-medium text-text-primary truncate">
                  {user?.full_name || "User"}
                </p>
                <p className="text-xs text-text-muted truncate">{user?.email}</p>
              </div>
            )}
          </div>
          <button
            onClick={handleLogout}
            className="flex items-center gap-3 px-3 py-2 rounded-lg text-sm text-text-muted hover:text-danger hover:bg-danger/5 transition-all w-full"
          >
            <LogOut className="w-4 h-4 shrink-0" />
            {sidebarOpen && <span>Sign out</span>}
          </button>
        </div>
      </aside>

      {/* ====== MAIN CONTENT AREA ====== */}
      <div className="flex-1 flex flex-col overflow-hidden">
        {/* Topbar */}
        <header className="h-14 glass-card rounded-none border-0 border-b border-glass-border flex items-center justify-between px-4 shrink-0 z-20">
          <div className="flex items-center gap-3">
            <button
              onClick={toggleSidebar}
              aria-label={sidebarOpen ? "Close menu" : "Open menu"}
              aria-expanded={sidebarOpen}
              className="p-1.5 rounded-lg hover:bg-glass-hover transition-colors"
            >
              {sidebarOpen ? (
                <X className="w-4 h-4 text-text-secondary" />
              ) : (
                <Menu className="w-4 h-4 text-text-secondary" />
              )}
            </button>
            <div className="flex items-center gap-2">
              <Flame className="w-4 h-4 text-accent" />
              <span className="text-sm font-medium text-text-primary">
                {pageTitle}
              </span>
            </div>
          </div>

          {pathname === "/dashboard" && (
            <div className="flex items-center gap-2">
              <div className="relative">
                <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-3.5 h-3.5 text-text-muted" />
                <input
                  type="text"
                  aria-label="Search leads"
                  placeholder="Search leads..."
                  className="glass-input pl-9 pr-4 py-1.5 text-xs w-36 sm:w-48"
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                />
              </div>
            </div>
          )}
        </header>

        {/* Content */}
        <main className="flex-1 overflow-auto p-4">{children}</main>
      </div>
    </div>
  );
}

// ─── Outer layout — wraps shell in Suspense for Next.js SSG ──────────────────
export default function DashboardLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return (
    <Suspense
      fallback={
        <div className="flex h-screen items-center justify-center">
          <div className="w-8 h-8 rounded-full border-2 border-accent border-t-transparent animate-spin" />
        </div>
      }
    >
      <DashboardShell>{children}</DashboardShell>
    </Suspense>
  );
}
