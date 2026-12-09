"use client";

import { Spinner } from "@/components/ui/spinner";
import { useState } from "react";
import Link from "next/link";
import { useForm } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { z } from "zod";
import { AuthCard } from "@/components/shell/brand";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { createClient } from "@/lib/supabase/client";
import { authErrorMessage, isNetworkError } from "@/lib/supabase/auth-errors";

/**
 * Forgot-password page (C1). Sends a Supabase recovery email that links back
 * to /reset-password. We always show a success state (even for unknown emails)
 * so the form can't be used to enumerate accounts.
 */
const schema = z.object({
  email: z.string().email("Please enter a valid email address"),
});

type FormData = z.infer<typeof schema>;

export default function ForgotPasswordPage() {
  const [serverError, setServerError] = useState<string | null>(null);
  const [isLoading, setIsLoading] = useState(false);
  const [sent, setSent] = useState(false);

  const {
    register,
    handleSubmit,
    formState: { errors },
  } = useForm<FormData>({ resolver: zodResolver(schema) });

  async function onSubmit(data: FormData) {
    setIsLoading(true);
    setServerError(null);

    const supabase = createClient();
    const { error } = await supabase.auth.resetPasswordForEmail(data.email, {
      redirectTo: `${window.location.origin}/reset-password`,
    });

    setIsLoading(false);
    // Don't leak whether the email exists — show the same success either way.
    if (error && isNetworkError(error)) {
      setServerError(authErrorMessage(error));
      return;
    }
    if (error && !/rate|limit/i.test(error.message)) {
      setSent(true);
      return;
    }
    if (error) {
      setServerError(authErrorMessage(error));
      return;
    }
    setSent(true);
  }

  return (
    <AuthCard title="Reset your password" subtitle="We’ll email you a secure link to set a new one.">

        {sent ? (
          <div className="space-y-5">
            <div className="p-3 rounded-lg bg-success/10 border border-success/20 text-success text-sm">
              If an account exists for that email, a reset link is on its way.
              Check your inbox (and spam).
            </div>
            <Button asChild className="w-full"><Link href="/login">Back to sign in</Link></Button>
          </div>
        ) : (
          <form onSubmit={handleSubmit(onSubmit)} className="space-y-5">
            {serverError && (
              <div className="p-3 rounded-lg bg-destructive/10 border border-destructive/20 text-destructive text-sm">
                {serverError}
              </div>
            )}

            <div>
              <Label htmlFor="forgot-email">
                Email
              </Label>
              <Input
                id="forgot-email"
                type="email"
                autoComplete="email"
                
                placeholder="you@company.com"
                {...register("email")}
              />
              {errors.email && (
                <p className="text-destructive text-xs mt-1.5">
                  {errors.email.message}
                </p>
              )}
            </div>

            <Button type="submit" disabled={isLoading} className="w-full">
              {isLoading && <Spinner className="text-primary-foreground" />}
              {isLoading ? "Sending..." : "Send reset link"}
            </Button>
          </form>
        )}

        <p className="text-center text-muted-foreground text-sm mt-6">
          Remembered it?{" "}
          <Link
            href="/login"
            className="font-medium text-primary hover:underline"
          >
            Sign in
          </Link>
        </p>
    </AuthCard>
  );
}
