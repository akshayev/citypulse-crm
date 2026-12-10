"use client";

import Link from "next/link";
import { Download, LogOut, Settings, User } from "lucide-react";
import { Avatar, AvatarFallback } from "@/components/ui/avatar";
import { Badge } from "@/components/ui/badge";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { useCurrentUser } from "@/lib/hooks/use-current-user";
import { cn } from "@/lib/utils";
import { useInstallAction } from "./install-app";
import { useSignOut } from "./use-sign-out";

export function UserMenu({ collapsed = false }: { collapsed?: boolean }) {
  const { user } = useCurrentUser();
  const signOut = useSignOut();
  const installAction = useInstallAction();
  const initial = (user?.name?.[0] || user?.email?.[0] || "?").toUpperCase();

  return (
    <>
      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <button
            aria-label="Account menu"
            className={cn(
              "flex w-full items-center gap-3 rounded-lg p-2 text-left transition-colors hover:bg-accent",
              collapsed && "justify-center"
            )}
          >
            <Avatar className="size-8">
              <AvatarFallback className="bg-primary/15 text-xs font-semibold text-primary">
                {initial}
              </AvatarFallback>
            </Avatar>
            {!collapsed && (
              <span className="min-w-0 flex-1">
                <span className="block truncate text-sm font-medium text-foreground">
                  {user?.name || user?.email?.split("@")[0] || "Account"}
                </span>
                <span className="block truncate text-xs text-muted-foreground">
                  {user?.role === "admin" ? "Admin" : "Sales rep"}
                </span>
              </span>
            )}
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent side="top" align="start" className="w-60">
          <DropdownMenuLabel className="space-y-1">
            <div className="truncate text-sm font-medium">{user?.name || "Signed in"}</div>
            <div className="truncate text-xs font-normal text-muted-foreground">{user?.email}</div>
            <Badge variant="secondary" className="mt-1">
              {user?.role === "admin" ? "Admin" : "Sales rep"}
            </Badge>
          </DropdownMenuLabel>
          <DropdownMenuSeparator />
          <DropdownMenuItem asChild>
            <Link href="/dashboard/account">
              <User className="size-4" /> Account
            </Link>
          </DropdownMenuItem>
          <DropdownMenuItem asChild>
            <Link href="/dashboard/settings">
              <Settings className="size-4" /> Settings
            </Link>
          </DropdownMenuItem>
          {installAction.available && (
            <DropdownMenuItem onSelect={() => void installAction.run()}>
              <Download className="size-4" /> Install app
            </DropdownMenuItem>
          )}
          <DropdownMenuSeparator />
          <DropdownMenuItem variant="destructive" onSelect={() => void signOut()}>
            <LogOut className="size-4" /> Sign out
          </DropdownMenuItem>
        </DropdownMenuContent>
      </DropdownMenu>
      {installAction.help}
    </>
  );
}
