"use client";

import { formatDistanceToNow } from "date-fns";
import { MoreHorizontal } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { cn } from "@/lib/utils";
import { displayName, initials, type MemberStatus, type TeamMember } from "@/lib/team/data";
import { titleCase } from "./cities-input";

export type MemberAction = "edit" | "role" | "link" | "deactivate" | "reactivate";

const STATUS: Record<MemberStatus, { label: string; className: string }> = {
  active: { label: "Active", className: "border-success/30 bg-success/10 text-success" },
  invited: { label: "Invited", className: "border-info/30 bg-info/10 text-info" },
  deactivated: { label: "Deactivated", className: "text-muted-foreground" },
};

function StatusBadge({ status }: { status: MemberStatus }) {
  return (
    <Badge variant="outline" className={STATUS[status].className}>
      {STATUS[status].label}
    </Badge>
  );
}

function lastSeen(m: TeamMember) {
  if (m.status === "invited") return m.invited_at ? `Invited ${formatDistanceToNow(new Date(m.invited_at), { addSuffix: true })}` : "Invited";
  return m.last_sign_in_at ? formatDistanceToNow(new Date(m.last_sign_in_at), { addSuffix: true }) : "Never";
}

function cityText(m: TeamMember) {
  if (m.role === "admin") return "—";
  return m.cities.length ? m.cities.map(titleCase).join(", ") : "None";
}

function MemberMenu({
  member,
  meId,
  onAction,
}: {
  member: TeamMember;
  meId: string | undefined;
  onAction: (a: MemberAction, m: TeamMember) => void;
}) {
  const self = member.id === meId;
  const name = displayName(member, member.email);
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button variant="ghost" size="icon" className="size-8" aria-label={`Actions for ${name}`}>
          <MoreHorizontal className="size-4" />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" className="w-56">
        {member.active && member.role === "sales_rep" && (
          <DropdownMenuItem onSelect={() => onAction("edit", member)}>Edit cities and limit</DropdownMenuItem>
        )}
        {member.status === "invited" && (
          <DropdownMenuItem onSelect={() => onAction("link", member)}>Copy invite link</DropdownMenuItem>
        )}
        {member.active && (
          <DropdownMenuItem disabled={self} onSelect={() => onAction("role", member)}>
            {member.role === "admin" ? "Make sales rep" : "Make admin"}
          </DropdownMenuItem>
        )}
        <DropdownMenuSeparator />
        {member.active ? (
          <DropdownMenuItem variant="destructive" disabled={self} onSelect={() => onAction("deactivate", member)}>
            Deactivate
          </DropdownMenuItem>
        ) : (
          <DropdownMenuItem onSelect={() => onAction("reactivate", member)}>Reactivate</DropdownMenuItem>
        )}
        {self && <DropdownMenuLabel className="text-xs font-normal text-muted-foreground">You can&apos;t change your own role or deactivate yourself.</DropdownMenuLabel>}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

function Person({ m, meId }: { m: TeamMember; meId: string | undefined }) {
  const name = displayName(m, m.email);
  return (
    <div className="flex min-w-0 items-center gap-3">
      <span
        aria-hidden
        className={cn(
          "inline-flex size-8 shrink-0 items-center justify-center rounded-full text-xs font-semibold",
          m.active ? "bg-primary/10 text-primary" : "bg-muted text-muted-foreground"
        )}
      >
        {initials(m.full_name || m.email)}
      </span>
      <div className="min-w-0">
        <p className="truncate text-sm font-medium">
          {name}
          {m.id === meId && <span className="font-normal text-muted-foreground"> (you)</span>}
        </p>
        <p className="truncate text-xs text-muted-foreground">{m.email}</p>
      </div>
    </div>
  );
}

export function TeamTable({
  members,
  meId,
  onAction,
}: {
  members: TeamMember[];
  meId: string | undefined;
  onAction: (a: MemberAction, m: TeamMember) => void;
}) {
  return (
    <>
      {/* Phones: one card per person */}
      <ul className="space-y-2 md:hidden" aria-label="Team">
        {members.map((m) => (
          <li key={m.id} className={cn("rounded-xl border bg-card p-3", !m.active && "opacity-70")}>
            <div className="flex items-start justify-between gap-2">
              <Person m={m} meId={meId} />
              <MemberMenu member={m} meId={meId} onAction={onAction} />
            </div>
            <div className="mt-2 flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
              <StatusBadge status={m.status} />
              <span>{m.role === "admin" ? "Admin" : "Sales rep"}</span>
              <span>· {m.open_leads} open</span>
              {m.role === "sales_rep" && <span>· {cityText(m)} (up to {m.daily_cap}/day)</span>}
            </div>
          </li>
        ))}
      </ul>

      {/* Desktop table */}
      <div className="hidden rounded-xl border bg-card md:block">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Person</TableHead>
              <TableHead>Role</TableHead>
              <TableHead>Status</TableHead>
              <TableHead>Cities</TableHead>
              <TableHead className="text-right">Per day</TableHead>
              <TableHead className="text-right">Open leads</TableHead>
              <TableHead className="text-right">New today</TableHead>
              <TableHead>Last signed in</TableHead>
              <TableHead className="w-10">
                <span className="sr-only">Actions</span>
              </TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {members.map((m) => (
              <TableRow key={m.id} className={cn(!m.active && "opacity-70")}>
                <TableCell className="max-w-64">
                  <Person m={m} meId={meId} />
                </TableCell>
                <TableCell>{m.role === "admin" ? "Admin" : "Sales rep"}</TableCell>
                <TableCell>
                  <StatusBadge status={m.status} />
                </TableCell>
                <TableCell className="max-w-48 truncate text-muted-foreground" title={cityText(m)}>
                  {cityText(m)}
                </TableCell>
                <TableCell className="text-right tabular-nums">{m.role === "admin" ? "—" : m.daily_cap}</TableCell>
                <TableCell className="text-right tabular-nums">{m.open_leads}</TableCell>
                <TableCell className="text-right tabular-nums">{m.role === "admin" ? "—" : m.auto_today}</TableCell>
                <TableCell className="whitespace-nowrap text-muted-foreground">{lastSeen(m)}</TableCell>
                <TableCell>
                  <MemberMenu member={m} meId={meId} onAction={onAction} />
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </div>
    </>
  );
}
