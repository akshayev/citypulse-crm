"use client";

export const dynamic = "force-dynamic";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { useSignOut } from "@/components/shell/use-sign-out";
import { useInstallAction } from "@/components/shell/install-app";
import { createClient } from "@/lib/supabase/client";
import { toast } from "sonner";
import { User, Lock, LogOut, Download } from "lucide-react";

/**
 * Account / profile page (C3). Lets a signed-in user update their display name
 * and password, and sign out. Role lives in profiles and is changed only by an
 * admin on the Team page.
 */
export default function AccountPage() {
  const signOut = useSignOut();
  const installAction = useInstallAction();
  const router = useRouter();
  const [email, setEmail] = useState("");
  const [fullName, setFullName] = useState("");
  const [loaded, setLoaded] = useState(false);
  const [savingProfile, setSavingProfile] = useState(false);

  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [savingPassword, setSavingPassword] = useState(false);

  useEffect(() => {
    const supabase = createClient();
    supabase.auth.getUser().then(({ data }) => {
      if (data?.user) {
        setEmail(data.user.email ?? "");
        setFullName(data.user.user_metadata?.full_name ?? "");
      }
      setLoaded(true);
    });
  }, []);

  async function saveProfile(e: React.FormEvent) {
    e.preventDefault();
    setSavingProfile(true);
    const supabase = createClient();
    const { error } = await supabase.auth.updateUser({
      data: { full_name: fullName.trim() },
    });
    setSavingProfile(false);
    if (error) {
      toast.error(`Could not save: ${error.message}`);
      return;
    }
    toast.success("Profile updated.");
    router.refresh();
  }

  async function savePassword(e: React.FormEvent) {
    e.preventDefault();
    if (password.length < 6) {
      toast.error("Password must be at least 6 characters.");
      return;
    }
    if (password !== confirm) {
      toast.error("Passwords don't match.");
      return;
    }
    setSavingPassword(true);
    const supabase = createClient();
    const { error } = await supabase.auth.updateUser({ password, data: { password_set: true } });
    setSavingPassword(false);
    if (error) {
      toast.error(`Could not update password: ${error.message}`);
      return;
    }
    setPassword("");
    setConfirm("");
    toast.success("Password updated.");
  }

  if (!loaded) {
    return (
      <div className="flex items-center justify-center h-64">
        <Spinner className="size-8" />
      </div>
    );
  }

  return (
    <div className="max-w-2xl mx-auto space-y-6 animate-fade-in">
      <p className="text-sm text-muted-foreground">Manage your profile and password</p>

      {/* Profile */}
      <form onSubmit={saveProfile} className="rounded-xl border bg-card text-card-foreground shadow-sm p-6 space-y-5">
        <div className="flex items-center gap-2 text-foreground font-semibold text-sm">
          <User className="w-4 h-4 text-primary" /> Profile
        </div>

        <div>
          <Label htmlFor="account-email">Email</Label>
          <Input
            id="account-email"
            type="email"
            value={email}
            disabled
            className="opacity-60"
          />
          <p className="text-xs text-muted-foreground mt-1.5">
            Email changes aren&apos;t supported here.
          </p>
        </div>

        <div>
          <Label htmlFor="account-name">
            Full name
          </Label>
          <Input
            id="account-name"
            type="text"
            value={fullName}
            onChange={(e) => setFullName(e.target.value)}
            autoComplete="name"
            placeholder="Your name"
          />
        </div>

        <Button type="submit" disabled={savingProfile}>
          {savingProfile && <Spinner className="text-primary-foreground" />}
          Save profile
        </Button>
      </form>

      {/* Password */}
      <form id="change-password" onSubmit={savePassword} className="rounded-xl border bg-card text-card-foreground shadow-sm p-6 space-y-5 scroll-mt-6">
        <div className="flex items-center gap-2 text-foreground font-semibold text-sm">
          <Lock className="w-4 h-4 text-primary" /> Change password
        </div>

        <div>
          <Label htmlFor="account-password">
            New password
          </Label>
          <Input
            id="account-password"
            type="password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            autoComplete="new-password"
            placeholder="••••••••"
          />
        </div>

        <div>
          <Label htmlFor="account-confirm">
            Confirm new password
          </Label>
          <Input
            id="account-confirm"
            type="password"
            value={confirm}
            onChange={(e) => setConfirm(e.target.value)}
            autoComplete="new-password"
            placeholder="••••••••"
          />
        </div>

        <Button type="submit" disabled={savingPassword}>
          {savingPassword && <Spinner className="text-primary-foreground" />}
          Update password
        </Button>
      </form>

      {/* Install as an app */}
      {installAction.available && (
        <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-6 flex items-center justify-between gap-4">
          <div>
            <p className="text-sm font-medium text-foreground">Install the app</p>
            <p className="text-xs text-muted-foreground mt-0.5">
              Open CityPulse from your Home Screen, full screen, with reminders.
            </p>
          </div>
          <Button variant="outline" onClick={() => void installAction.run()}>
            <Download className="w-4 h-4" /> Install
          </Button>
          {installAction.help}
        </div>
      )}

      {/* Sign out */}
      <div className="rounded-xl border bg-card text-card-foreground shadow-sm p-6 flex items-center justify-between">
        <div>
          <p className="text-sm font-medium text-foreground">Sign out</p>
          <p className="text-xs text-muted-foreground mt-0.5">
            End your session on this device.
          </p>
        </div>
        <Button variant="outline" onClick={() => void signOut()} className="border-destructive/30 text-destructive hover:bg-destructive/10 hover:text-destructive">
          <LogOut className="w-4 h-4" /> Sign out
        </Button>
      </div>
    </div>
  );
}
