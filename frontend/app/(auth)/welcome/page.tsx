"use client";

import { useEffect, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useForm } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { useQueryClient } from "@tanstack/react-query";
import { z } from "zod";
import { toast } from "sonner";
import { AuthCard } from "@/components/shell/brand";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Spinner } from "@/components/ui/spinner";
import { createClient } from "@/lib/supabase/client";
import { authErrorMessage } from "@/lib/supabase/auth-errors";

const schema = z
  .object({
    fullName: z.string().trim().min(1, "Enter your name").max(120, "Keep it under 120 characters"),
    password: z.string().min(8, "Use at least 8 characters"),
    confirmPassword: z.string(),
  })
  .refine((d) => d.password === d.confirmPassword, {
    message: "Passwords don't match",
    path: ["confirmPassword"],
  });

type FormData = z.infer<typeof schema>;

/**
 * First stop after an invite link: the person is already signed in by
 * /auth/confirm; here they confirm their name and choose a password.
 */
export default function WelcomePage() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const [phase, setPhase] = useState<"loading" | "ready" | "nosession">("loading");
  const [email, setEmail] = useState("");
  const [serverError, setServerError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const {
    register,
    handleSubmit,
    reset,
    formState: { errors },
  } = useForm<FormData>({ resolver: zodResolver(schema), defaultValues: { fullName: "", password: "", confirmPassword: "" } });

  useEffect(() => {
    createClient()
      .auth.getUser()
      .then(({ data }) => {
        const u = data.user;
        if (!u) {
          setPhase("nosession");
          return;
        }
        setEmail(u.email ?? "");
        reset({ fullName: (u.user_metadata?.full_name as string | undefined) ?? "", password: "", confirmPassword: "" });
        setPhase("ready");
      });
  }, [reset]);

  async function onSubmit(data: FormData) {
    setSaving(true);
    setServerError(null);
    const { error } = await createClient().auth.updateUser({
      password: data.password,
      data: { full_name: data.fullName.trim(), password_set: true },
    });
    setSaving(false);
    if (error) {
      setServerError(authErrorMessage(error));
      return;
    }
    queryClient.invalidateQueries({ queryKey: ["current-user"] });
    queryClient.invalidateQueries({ queryKey: ["team"] });
    toast.success("You're all set. Welcome to CityPulse!");
    router.push("/dashboard");
    router.refresh();
  }

  return (
    <AuthCard title="Welcome to CityPulse" subtitle={phase === "ready" ? `Signed in as ${email}` : undefined}>
      {phase === "loading" && (
        <div className="flex items-center justify-center gap-2 py-6 text-sm text-muted-foreground">
          <Spinner /> Getting things ready...
        </div>
      )}

      {phase === "nosession" && (
        <div className="space-y-5">
          <div className="rounded-lg border border-destructive/20 bg-destructive/10 p-3 text-sm text-destructive">
            This invite link has expired or was already used. Ask your admin for a new one, or sign in if you
            already chose a password.
          </div>
          <Button asChild className="w-full">
            <Link href="/login">Go to sign in</Link>
          </Button>
        </div>
      )}

      {phase === "ready" && (
        <form onSubmit={handleSubmit(onSubmit)} className="space-y-5" noValidate>
          <p className="text-sm text-muted-foreground">Choose a password to finish setting up your account.</p>
          {serverError && (
            <div role="alert" className="rounded-lg border border-destructive/20 bg-destructive/10 p-3 text-sm text-destructive">
              {serverError}
            </div>
          )}

          <div>
            <Label htmlFor="welcome-name">Your name</Label>
            <Input id="welcome-name" autoComplete="name" aria-invalid={!!errors.fullName} {...register("fullName")} />
            {errors.fullName && <p className="mt-1.5 text-xs text-destructive">{errors.fullName.message}</p>}
          </div>

          <div>
            <Label htmlFor="welcome-password">Password</Label>
            <Input
              id="welcome-password"
              type="password"
              autoComplete="new-password"
              aria-invalid={!!errors.password}
              {...register("password")}
            />
            {errors.password ? (
              <p className="mt-1.5 text-xs text-destructive">{errors.password.message}</p>
            ) : (
              <p className="mt-1.5 text-xs text-muted-foreground">At least 8 characters.</p>
            )}
          </div>

          <div>
            <Label htmlFor="welcome-confirm">Confirm password</Label>
            <Input
              id="welcome-confirm"
              type="password"
              autoComplete="new-password"
              aria-invalid={!!errors.confirmPassword}
              {...register("confirmPassword")}
            />
            {errors.confirmPassword && <p className="mt-1.5 text-xs text-destructive">{errors.confirmPassword.message}</p>}
          </div>

          <Button type="submit" disabled={saving} className="w-full">
            {saving && <Spinner className="text-primary-foreground" />}
            {saving ? "Saving..." : "Finish and open CityPulse"}
          </Button>
        </form>
      )}
    </AuthCard>
  );
}
