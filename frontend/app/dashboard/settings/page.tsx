"use client";

export const dynamic = "force-dynamic";

import Link from "next/link";
import { Lock, Palette } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { PushSettings } from "@/components/settings/push-settings";
import { DncSection } from "@/components/settings/dnc-section";
import { PrivacyCard } from "@/components/settings/privacy-card";
import { ThemeSegmented } from "@/components/shell/theme-toggle";
import { useRole } from "@/lib/hooks/use-role";

export default function SettingsPage() {
  const { isAdmin } = useRole();

  return (
    <div className="mx-auto max-w-4xl animate-fade-in space-y-6">
      <p className="text-sm text-muted-foreground">Manage your account and CRM preferences.</p>

      <PushSettings />

      <Card className="gap-3 p-5">
        <div className="flex items-center gap-2">
          <Palette className="size-5 text-primary" />
          <h2 className="text-base font-semibold">Appearance</h2>
        </div>
        <p className="text-sm text-muted-foreground">Choose light, dark, or follow your device.</p>
        <ThemeSegmented />
      </Card>

      <Card className="gap-3 p-5">
        <div className="flex items-center gap-2">
          <Lock className="size-5 text-primary" />
          <h2 className="text-base font-semibold">Password</h2>
        </div>
        <p className="text-sm text-muted-foreground">Change the password you use to sign in to CityPulse.</p>
        <div>
          <Button asChild variant="secondary" size="sm">
            <Link href="/dashboard/account#change-password">
              <Lock className="size-4" />
              Change password
            </Link>
          </Button>
        </div>
      </Card>

      <DncSection isAdmin={isAdmin} />

      {isAdmin && <PrivacyCard />}
    </div>
  );
}
